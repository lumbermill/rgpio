module Rgpio
  # A stepper motor whose four coil inputs are driven from GPIO lines, such as
  # a 28BYJ-48 behind a ULN2003 board.
  #
  #   Rgpio::StepperMotor.open(pins: [17, 18, 27, 22], steps_per_rev: 4096) do |motor|
  #     motor.step(512)       # 512 steps forward
  #     motor.step(-512)      # and back
  #     motor.rotate(90)      # a quarter turn
  #     motor.off             # no current through the coils
  #   end
  #
  # +pins+ are given in the order the coils are energised: IN1..IN4 on a
  # ULN2003 board, or A1, B1, A2, B2 on a dual H-bridge driving a bipolar
  # motor. If the motor turns the wrong way, reverse them.
  #
  # Each step writes all four lines in one ioctl (see {OutputGroup}) and waits
  # +delay+ seconds before the next. #step and #rotate return once the motor
  # has moved, so they block the calling thread.
  #
  # The coils stay energised between moves, holding the shaft; #off lets it
  # turn freely and stops the coils heating. #close turns them off before it
  # releases the lines, since a released line keeps its last level.
  class StepperMotor < Device
    # Coil patterns, one per step, for each drive mode. Wave drive energises
    # one coil at a time, full step two (more torque), and half step
    # alternates between one and two, giving twice the steps per revolution.
    SEQUENCES = {
      wave: [
        [1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1],
      ],
      full_step: [
        [1, 1, 0, 0], [0, 1, 1, 0], [0, 0, 1, 1], [1, 0, 0, 1],
      ],
      half_step: [
        [1, 0, 0, 0], [1, 1, 0, 0], [0, 1, 0, 0], [0, 1, 1, 0],
        [0, 0, 1, 0], [0, 0, 1, 1], [0, 0, 0, 1], [1, 0, 0, 1],
      ],
    }.freeze

    # Seconds between steps, per mode, unless the constructor, #step or
    # #rotate is given another. Full step and wave turn twice as far per step
    # as half step, so they need longer. On a 28BYJ-48 with no load at 5 V,
    # the shortest delays that kept every step were 0.001 (half step), 0.0016
    # (full step) and 0.0018 (wave); these are 1.7-2x that, leaving room for
    # a load on the shaft and a sagging supply.
    DEFAULT_DELAYS = {
      half_step: 0.002,
      full_step: 0.003,
      wave: 0.003,
    }.freeze

    # How far a step may come early to make up for a late one. A late step
    # (a GC pause, a busy CPU) pushes the rest back rather than having them
    # rushed, since a step that comes too soon can be missed by the motor; this
    # small allowance only absorbs sleep's usual overshoot so that the timing
    # does not drift over a long move.
    CATCH_UP = 0.000_2

    # @param pins          [Array<Integer>] the four GPIO lines, in coil order
    # @param steps_per_rev [Numeric] steps per output-shaft revolution in this
    #                      +mode+ (a 28BYJ-48 is about 2048 in full step and
    #                      4096 in half step; its gearing makes the exact figure
    #                      fractional)
    # @param mode          [:half_step, :full_step, :wave] drive mode
    # @param delay         [Numeric, nil] default seconds between steps; nil
    #                      for the mode's entry in DEFAULT_DELAYS
    # @param chip          [Chip, nil] chip to share, or nil to open one
    # @param consumer      [String] name shown in the kernel's request list
    def initialize(pins:, steps_per_rev:, mode: :half_step, delay: nil, chip: nil, consumer: "rgpio")
      raise ArgumentError, "pins must be 4 GPIO lines, got #{pins.inspect}" unless pins.is_a?(Array) && pins.size == 4
      unless steps_per_rev.is_a?(Numeric) && steps_per_rev.positive?
        raise ArgumentError, "steps_per_rev must be a positive number, got #{steps_per_rev.inspect}"
      end

      @sequence = SEQUENCES.fetch(mode) do
        raise ArgumentError, "mode must be one of #{SEQUENCES.keys.map(&:inspect).join(", ")}, got #{mode.inspect}"
      end
      @delay = validate_delay(delay || DEFAULT_DELAYS.fetch(mode))
      super(chip: chip)
      @mode = mode
      @steps_per_rev = steps_per_rev
      @phase = 0
      @position = 0
      @angle = nil
      @coils = OutputGroup.new(pins, chip: @chip, consumer: consumer)
    end

    # @return [Symbol] the drive mode
    attr_reader :mode

    # @return [Numeric] steps per revolution in this mode
    attr_reader :steps_per_rev

    # @return [Numeric] default seconds between steps
    attr_reader :delay

    # @return [Integer] steps moved from the start, forward positive
    attr_reader :position

    # @return [Array<Integer>] the four GPIO lines, in coil order
    def pins
      @coils.gpios
    end

    # @return [Float] #position in degrees
    def angle
      @position * 360.0 / @steps_per_rev
    end

    # Move by a number of steps: positive forward, negative backward.
    #
    # @param steps [Integer] steps to move
    # @param delay [Numeric] seconds between steps
    # @raise [ArgumentError] when steps is not an Integer or delay not positive
    def step(steps, delay: @delay)
      raise ArgumentError, "steps must be an Integer, got #{steps.inspect}" unless steps.is_a?(Integer)

      delay = validate_delay(delay)
      @angle = nil
      move(steps, delay)
    end

    # Turn by an angle: positive forward, negative backward.
    #
    # Each call moves to the nearest step to the angle reached by all the
    # rotations so far, so rounding does not add up: 360 calls of rotate(1)
    # make exactly one revolution.
    #
    # @param degrees [Numeric] angle to turn
    # @param delay   [Numeric] seconds between steps
    # @raise [ArgumentError] when degrees is not a number or delay not positive
    def rotate(degrees, delay: @delay)
      raise ArgumentError, "degrees must be a number, got #{degrees.inspect}" unless degrees.is_a?(Numeric)

      delay = validate_delay(delay)
      target = (@angle || (@position * 360r / @steps_per_rev)) + degrees.to_r
      move((target * @steps_per_rev / 360).round - @position, delay)
      @angle = target
      nil
    end

    # Cut the current to every coil, letting the shaft turn freely. The next
    # move carries on from the coil pattern it stopped at.
    def off
      @coils.off
    end

    private

    def move(steps, delay)
      assert_open!
      return nil if steps.zero?

      direction = steps.positive? ? 1 : -1
      due = monotonic_time
      steps.abs.times do
        wait_until(due)
        @phase = (@phase + direction) % @sequence.size
        @coils.value = @sequence[@phase]
        @position += direction
        due = [due + delay, monotonic_time + delay - CATCH_UP].max
      end
      # Hold the last pattern for a full step, so the rotor gets there before
      # the next move or #off.
      wait_until(due)
      nil
    end

    def wait_until(time)
      remaining = time - monotonic_time
      sleep(remaining) if remaining.positive?
    end

    def monotonic_time
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def validate_delay(delay)
      return delay if delay.is_a?(Numeric) && delay.positive?

      raise ArgumentError, "delay must be a positive number of seconds, got #{delay.inspect}"
    end

    def release_lines
      @coils.off
      @coils.close
    end
  end
end
