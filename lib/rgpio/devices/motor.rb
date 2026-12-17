module Rgpio
  # A DC motor behind a two-input driver such as the DRV8835 or SN754410:
  # one line drives it forward, the other backward.
  #
  #   motor = Rgpio::Motor.new(forward: 2, backward: 14)
  #   motor.forward
  #   sleep 5
  #   motor.backward
  #   sleep 5
  #   motor.stop
  #   motor.close
  #
  # Both lines are claimed in one request (an {OutputGroup}).
  #
  # Speed control needs PWM on both lines and is not supported yet; the motor
  # runs at full speed in either direction.
  class Motor < Device
    # Line levels as [forward, backward].
    LEVELS = {
      forward: [1, 0],
      backward: [0, 1],
      stop: [0, 0],
    }.freeze

    # @param forward  [Integer] GPIO line that drives the motor forward
    # @param backward [Integer] GPIO line that drives the motor backward
    # @param chip     [Chip, nil] chip to share, or nil to open one
    # @param consumer [String] name shown in the kernel's request list
    def initialize(forward:, backward:, chip: nil, consumer: "rgpio")
      super(chip: chip)
      @lines = OutputGroup.new([forward, backward], chip: @chip, consumer: consumer)
      @direction = :stop
    end

    def forward
      drive(:forward)
    end

    def backward
      drive(:backward)
    end

    def stop
      drive(:stop)
    end

    private

    # Going straight from one direction to the other drops the running line
    # in a write of its own first. One write of both lines is one ioctl, but a
    # GPIO driver without a multi-line write sets them one at a time, and the
    # driver chip must never be asked to source and sink the same output.
    def drive(direction)
      @lines.value = LEVELS[:stop] if reversing?(direction)
      @lines.value = LEVELS.fetch(direction)
      @direction = direction
      nil
    end

    def reversing?(direction)
      direction != :stop && @direction != :stop && direction != @direction
    end

    def release_lines
      stop
      @lines.close
    end
  end
end
