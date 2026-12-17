require_relative "../test_helper"
require "rgpio"

# Hardware-free tests for the high-level device API. Every device accepts a
# `chip:` so several devices can share one handle; these tests pass a fake chip
# instead, which keeps libgpiod (and any GPIO hardware) out of the picture.
class DevicesTest < Minitest::Test
  # Records what request_lines was asked for and hands back a FakeRequest.
  class FakeChip
    attr_reader :requests, :closed

    # Line levels a new request reads back before anything is written.
    attr_accessor :initial_values

    def initialize
      @requests = []
      @closed = false
      @initial_values = {}
    end

    def request_lines(**options)
      @requests << options
      FakeRequest.new(options.fetch(:offsets), @initial_values)
    end

    def close
      @closed = true
    end
  end

  class FakeRequest
    attr_reader :writes, :released

    # Edge events handed to the watcher thread, one batch per read.
    attr_accessor :event_batches

    def initialize(offsets, values = {})
      @offsets = offsets
      @writes = []
      @values = values.dup
      @released = false
      @event_batches = []
    end

    def set_value(offset, value)
      @writes << [offset, value]
      @values[offset] = value
    end

    def get_value(offset)
      @values.fetch(offset, :inactive)
    end

    # Each batch write is recorded whole, as one entry.
    def batch_writes
      @batch_writes ||= []
    end

    def set_values(values)
      batch_writes << values
      @values.merge!(values)
    end

    def get_values(offsets)
      offsets.to_h { |offset| [offset, get_value(offset)] }
    end

    def read_edge_events(**)
      batch = @event_batches.shift
      sleep 0.001
      batch || []
    end

    def release
      @released = true
    end
  end

  def setup
    @chip = FakeChip.new
  end

  # --- OutputDevice / LED --------------------------------------------- #

  def test_led_requests_an_output_line
    Rgpio::LED.new(4, chip: @chip)
    options = @chip.requests.first

    assert_equal [4], options[:offsets]
    assert_equal :output, options[:direction]
    assert_equal :inactive, options[:initial_value]
  end

  def test_led_on_off_and_toggle_drive_the_line
    led = Rgpio::LED.new(4, chip: @chip)
    led.on
    led.off
    led.toggle

    assert_equal [[4, :active], [4, :inactive], [4, :active]], request_for(led).writes
    assert_predicate led, :on?
  end

  def test_initial_value_is_passed_through
    Rgpio::LED.new(4, initial_value: true, chip: @chip)

    assert_equal :active, @chip.requests.first[:initial_value]
  end

  # --- chip ownership -------------------------------------------------- #

  def test_close_releases_the_line_but_not_a_borrowed_chip
    led = Rgpio::LED.new(4, chip: @chip)
    request = request_for(led)
    led.close

    assert_predicate request, :released
    refute @chip.closed, "a chip passed in by the caller must not be closed by the device"
    assert_predicate led, :closed?
  end

  def test_close_is_idempotent
    led = Rgpio::LED.new(4, chip: @chip)
    led.close
    led.close

    assert_predicate led, :closed?
  end

  # --- InputDevice bias mapping ---------------------------------------- #

  def test_pull_down_is_the_default_bias
    Rgpio::InputDevice.new(4, chip: @chip)

    assert_equal :pull_down, @chip.requests.first[:bias]
    assert_equal :input, @chip.requests.first[:direction]
    assert_equal :both, @chip.requests.first[:edge]
  end

  def test_pull_up_true_selects_pull_up_bias
    Rgpio::InputDevice.new(4, pull_up: true, chip: @chip)

    assert_equal :pull_up, @chip.requests.first[:bias]
  end

  def test_pull_up_nil_disables_bias
    Rgpio::InputDevice.new(4, pull_up: nil, chip: @chip)

    assert_equal :disabled, @chip.requests.first[:bias]
  end

  def test_invalid_pull_up_is_rejected
    assert_raises(ArgumentError) { Rgpio::InputDevice.new(4, pull_up: :up, chip: @chip) }
  end

  def test_button_debounces_by_default_and_motion_sensor_does_not
    Rgpio::Button.new(4, chip: @chip)
    Rgpio::MotionSensor.new(5, chip: @chip)

    assert_equal Rgpio::Button::DEBOUNCE_US, @chip.requests[0][:debounce_us]
    assert_equal 0, @chip.requests[1][:debounce_us]
  end

  # --- edge callbacks --------------------------------------------------- #

  def test_button_dispatches_pressed_and_released
    button = Rgpio::Button.new(4, chip: @chip)
    request_for(button).event_batches = [
      [{ type: :rising, offset: 4, timestamp_ns: 1 }],
      [{ type: :falling, offset: 4, timestamp_ns: 2 }],
    ]

    seen = Queue.new
    button.when_pressed  { seen << :pressed }
    button.when_released { seen << :released }

    assert_equal :pressed, seen.pop
    assert_equal :released, seen.pop
    button.close
  end

  def test_motion_sensor_dispatches_when_motion
    sensor = Rgpio::MotionSensor.new(4, chip: @chip)
    request_for(sensor).event_batches = [[{ type: :rising, offset: 4, timestamp_ns: 1 }]]

    seen = Queue.new
    sensor.when_motion { seen << :motion }

    assert_equal :motion, seen.pop
    sensor.close
  end

  def test_a_raising_callback_does_not_stop_the_watcher
    button = Rgpio::Button.new(4, chip: @chip)
    request_for(button).event_batches = [
      [{ type: :rising, offset: 4, timestamp_ns: 1 }],
      [{ type: :rising, offset: 4, timestamp_ns: 2 }],
    ]

    seen = Queue.new
    calls = 0
    _out, err = capture_io do
      button.when_pressed do
        calls += 1
        seen << calls
        raise "boom" if calls == 1
      end

      assert_equal 1, seen.pop
      assert_equal 2, seen.pop
      button.close
    end

    assert_match(/callback for GPIO4 raised RuntimeError: boom/, err)
  end

  def test_callbacks_require_a_block
    button = Rgpio::Button.new(4, chip: @chip)

    assert_raises(ArgumentError) { button.when_pressed }
  end

  def test_close_stops_the_watcher_thread_before_releasing
    button = Rgpio::Button.new(4, chip: @chip)
    button.when_pressed { nil }
    button.close

    assert_predicate request_for(button), :released
  end

  # --- Motor ------------------------------------------------------------ #

  def test_motor_claims_both_lines_in_one_request
    Rgpio::Motor.new(forward: 2, backward: 14, chip: @chip)

    assert_equal([[2, 14]], @chip.requests.map { |o| o[:offsets] })
    assert_equal :output, @chip.requests.first[:direction]
  end

  def test_motor_drives_one_line_per_direction
    motor = Rgpio::Motor.new(forward: 2, backward: 14, chip: @chip)
    motor.forward
    motor.stop
    motor.backward
    motor.backward

    assert_equal [[1, 0], [0, 0], [0, 1], [0, 1]], motor_patterns(motor)
  end

  def test_motor_drops_the_running_line_before_reversing
    motor = Rgpio::Motor.new(forward: 2, backward: 14, chip: @chip)
    motor.forward
    motor.backward
    motor.forward

    assert_equal [[1, 0], [0, 0], [0, 1], [0, 0], [1, 0]], motor_patterns(motor)
  end

  def test_motor_stops_and_releases_both_lines_on_close
    motor = Rgpio::Motor.new(forward: 2, backward: 14, chip: @chip)
    motor.forward
    motor.close

    assert_predicate request_for(motor.instance_variable_get(:@lines)), :released
    assert_equal [0, 0], motor_patterns(motor).last
  end

  # --- OutputGroup ------------------------------------------------------ #

  def test_group_claims_every_line_in_one_request
    Rgpio::OutputGroup.new([17, 18, 27, 22], chip: @chip)
    options = @chip.requests.first

    assert_equal 1, @chip.requests.size
    assert_equal [17, 18, 27, 22], options[:offsets]
    assert_equal :output, options[:direction]
    assert_equal :inactive, options[:initial_value]
  end

  def test_group_value_writes_all_lines_at_once_and_reads_them_back
    group = Rgpio::OutputGroup.new([17, 18, 27, 22], chip: @chip)
    group.value = [1, true, 0, false]

    assert_equal [{ 17 => :active, 18 => :active, 27 => :inactive, 22 => :inactive }],
                 request_for(group).batch_writes
    assert_equal [true, true, false, false], group.value
  end

  def test_group_bits_put_the_first_line_in_bit_zero
    group = Rgpio::OutputGroup.new([17, 18, 27, 22], chip: @chip)
    group.bits = 0b0011

    assert_equal [true, true, false, false], group.value
    assert_equal 0b0011, group.bits
  end

  def test_group_on_off_and_toggle_cover_every_line
    group = Rgpio::OutputGroup.new([17, 18], chip: @chip)
    group.on

    assert_equal [true, true], group.value
    group.value = [1, 0]
    group.toggle

    assert_equal [false, true], group.value
    group.off

    assert_equal [false, false], group.value
    assert_equal 4, request_for(group).batch_writes.size
  end

  def test_group_rejects_values_of_the_wrong_size_or_kind_without_writing
    group = Rgpio::OutputGroup.new([17, 18], chip: @chip)

    assert_raises(ArgumentError) { group.value = [1] }
    assert_raises(ArgumentError) { group.value = [1, :high] }
    assert_raises(ArgumentError) { group.bits = 0b100 }
    assert_raises(ArgumentError) { group.bits = -1 }
    assert_empty request_for(group).batch_writes
  end

  def test_group_rejects_bad_line_lists
    assert_raises(ArgumentError) { Rgpio::OutputGroup.new([], chip: @chip) }
    assert_raises(ArgumentError) { Rgpio::OutputGroup.new([17, 17], chip: @chip) }
    assert_raises(ArgumentError) { Rgpio::OutputGroup.new(17, chip: @chip) }
    assert_empty @chip.requests
  end

  def test_group_releases_its_request_and_refuses_writes_after_close
    group = Rgpio::OutputGroup.new([17, 18], chip: @chip)
    group.close

    assert_predicate request_for(group), :released
    assert_raises(Rgpio::Error) { group.on }
  end

  # --- StepperMotor ------------------------------------------------------ #

  def test_stepper_claims_its_four_pins_in_one_request
    Rgpio::StepperMotor.new(pins: [17, 18, 27, 22], steps_per_rev: 4096, chip: @chip)

    assert_equal([[17, 18, 27, 22]], @chip.requests.map { |o| o[:offsets] })
  end

  def test_stepper_walks_the_half_step_sequence_forward_and_back
    motor = new_stepper
    motor.step(3)
    motor.step(-2)

    assert_equal [[1, 1, 0, 0], [0, 1, 0, 0], [0, 1, 1, 0], [0, 1, 0, 0], [1, 1, 0, 0]], coil_patterns(motor)
    assert_equal 1, motor.position
  end

  def test_stepper_wraps_around_the_sequence
    motor = new_stepper(mode: :full_step)
    motor.step(-1)
    motor.step(5)

    assert_equal [[1, 0, 0, 1], [1, 1, 0, 0], [0, 1, 1, 0], [0, 0, 1, 1], [1, 0, 0, 1], [1, 1, 0, 0]],
                 coil_patterns(motor)
  end

  def test_stepper_wave_mode_energises_one_coil_at_a_time
    motor = new_stepper(mode: :wave)
    motor.step(4)

    assert_equal [[0, 1, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1], [1, 0, 0, 0]], coil_patterns(motor)
  end

  def test_stepper_rotate_converts_degrees_to_steps
    motor = new_stepper(steps_per_rev: 4096)
    motor.rotate(90)

    assert_equal 1024, motor.position
    assert_in_delta 90.0, motor.angle
    motor.rotate(-45)

    assert_equal 512, motor.position
  end

  def test_stepper_rotate_does_not_accumulate_rounding
    motor = new_stepper(steps_per_rev: 100) # 0.277... steps per degree
    360.times { motor.rotate(1) }

    assert_equal 100, motor.position
  end

  def test_stepper_rotate_accepts_a_fractional_steps_per_rev
    motor = new_stepper(steps_per_rev: 4075.7728395)
    motor.rotate(360)

    assert_equal 4076, motor.position
  end

  def test_stepper_rotate_after_step_starts_from_the_actual_position
    motor = new_stepper(steps_per_rev: 100)
    motor.rotate(1)  # 0.28 steps: stays at 0, 1 degree owed
    motor.step(10)   # forgets the owed degree
    motor.rotate(36) # 10 more steps from 36 degrees

    assert_equal 20, motor.position
  end

  def test_stepper_off_drops_every_coil_and_resumes_the_sequence
    motor = new_stepper(mode: :full_step)
    motor.step(1)
    motor.off
    motor.step(1)

    writes = request_for(motor.instance_variable_get(:@coils)).batch_writes

    assert_equal [:inactive] * 4, writes[1].values
    assert_equal [[0, 1, 1, 0], [0, 0, 0, 0], [0, 0, 1, 1]], coil_patterns(motor)
  end

  def test_stepper_close_turns_the_coils_off_before_releasing
    motor = new_stepper
    coils = motor.instance_variable_get(:@coils)
    motor.step(1)
    motor.close

    assert_equal [:inactive] * 4, request_for(coils).batch_writes.last.values
    assert_predicate request_for(coils), :released
    assert_raises(Rgpio::Error) { motor.step(1) }
  end

  def test_stepper_open_closes_after_the_block
    motor = Rgpio::StepperMotor.open(pins: [17, 18, 27, 22], steps_per_rev: 4096, delay: 0.000_1, chip: @chip) do |m|
      m.step(2)
      m
    end

    assert_predicate motor, :closed?
  end

  def test_stepper_waits_delay_between_steps
    motor = new_stepper(delay: 0.005)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    motor.step(4)
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    assert_operator elapsed, :>=, 0.019
  end

  def test_stepper_default_delay_depends_on_the_mode
    delays = %i[half_step full_step wave].map do |mode|
      Rgpio::StepperMotor.new(pins: [17, 18, 27, 22], steps_per_rev: 4096, mode: mode, chip: @chip).delay
    end

    assert_equal [0.002, 0.003, 0.003], delays
    assert_equal 0.005, new_stepper(mode: :wave, delay: 0.005).delay
  end

  def test_stepper_rejects_bad_arguments
    assert_raises(ArgumentError) { new_stepper(pins: [17, 18, 27]) }
    assert_raises(ArgumentError) { new_stepper(mode: :micro_step) }
    assert_raises(ArgumentError) { new_stepper(steps_per_rev: 0) }
    assert_raises(ArgumentError) { new_stepper(delay: 0) }
    motor = new_stepper

    assert_raises(ArgumentError) { motor.step(1.5) }
    assert_raises(ArgumentError) { motor.step(1, delay: -1) }
    assert_raises(ArgumentError) { motor.rotate("90") }
  end

  # --- RotaryEncoder ----------------------------------------------------- #

  # Phase states as [A, B] levels for one detent, starting from rest (both high).
  CLOCKWISE = [[0, 1], [0, 0], [1, 0], [1, 1]].freeze
  COUNTER_CLOCKWISE = [[1, 0], [0, 0], [0, 1], [1, 1]].freeze

  def test_encoder_requests_both_phases_in_one_request
    Rgpio::RotaryEncoder.new(a: 17, b: 18, chip: @chip).close
    options = @chip.requests.first

    assert_equal 1, @chip.requests.size
    assert_equal [17, 18], options[:offsets]
    assert_equal :both, options[:edge]
    assert_equal :pull_up, options[:bias]
    assert_equal 0, options[:debounce_us]
  end

  def test_encoder_counts_a_clockwise_detent_and_fires_callbacks
    encoder = new_encoder
    request_for(encoder).event_batches = [events_for(CLOCKWISE)]

    seen = Queue.new
    encoder.when_rotated_clockwise         { seen << [:cw, encoder.steps] }
    encoder.when_rotated_counter_clockwise { seen << [:ccw, encoder.steps] }
    encoder.when_rotated                   { seen << [:rotated, encoder.steps] }

    assert_equal [:cw, 1], seen.pop
    assert_equal [:rotated, 1], seen.pop
    encoder.close
  end

  def test_encoder_counts_counter_clockwise_detents
    encoder = with_encoder { |e| turn(e, COUNTER_CLOCKWISE * 2) }

    assert_equal(-2, encoder.steps)
  end

  def test_encoder_ignores_bounce_within_a_detent
    bouncy = [[0, 1], [1, 1], [0, 1], [0, 0], [1, 0], [0, 0], [1, 0], [1, 1]]
    encoder = with_encoder { |e| turn(e, bouncy) }

    assert_equal 1, encoder.steps
  end

  def test_encoder_drops_a_half_turn_and_back
    encoder = with_encoder { |e| turn(e, [[0, 1], [0, 0], [0, 1], [1, 1]]) }

    assert_equal 0, encoder.steps
  end

  def test_encoder_ignores_a_repeated_edge
    repeated = [[0, 1], [0, 1], [0, 0], [1, 0], [1, 1]]
    encoder = with_encoder { |e| turn(e, repeated) }

    assert_equal 1, encoder.steps
  end

  def test_encoder_stops_at_max_steps_but_still_fires
    calls = 0
    encoder = with_encoder(max_steps: 2) do |e|
      e.when_rotated { calls += 1 }
      turn(e, CLOCKWISE * 3)
    end

    assert_equal 2, encoder.steps
    assert_in_delta 1.0, encoder.value
    assert_equal 3, calls
  end

  def test_encoder_wraps_to_the_other_end
    encoder = with_encoder(max_steps: 2, wrap: true) { |e| turn(e, CLOCKWISE * 3) }

    assert_equal(-2, encoder.steps)
  end

  def test_encoder_steps_setter_is_bounded
    encoder = with_encoder(max_steps: 4)
    encoder.steps = 10

    assert_equal 4, encoder.steps
    encoder.steps = -2

    assert_in_delta(-0.5, encoder.value)
  end

  def test_encoder_without_max_steps_is_unbounded
    encoder = with_encoder(max_steps: 0) { |e| turn(e, CLOCKWISE * 20) }

    assert_equal 20, encoder.steps
    assert_in_delta 0.0, encoder.value
  end

  def test_encoder_with_pull_down_rests_with_both_phases_low
    @chip.initial_values = {}
    encoder = Rgpio::RotaryEncoder.new(a: 17, b: 18, pull_up: false, chip: @chip)
    turn(encoder, [[1, 0], [1, 1], [0, 1], [0, 0]])
    encoder.close

    assert_equal :pull_down, @chip.requests.first[:bias]
    assert_equal 1, encoder.steps
  end

  def test_encoder_rejects_a_negative_max_steps
    assert_raises(ArgumentError) { Rgpio::RotaryEncoder.new(a: 17, b: 18, max_steps: -1, chip: @chip) }
    assert_empty @chip.requests
  end

  def test_encoder_close_releases_the_request
    encoder = new_encoder
    encoder.close

    assert_predicate request_for(encoder), :released
  end

  # --- Rgpio.pause ------------------------------------------------------- #

  def test_pause_returns_when_interrupted
    main = Thread.current
    Thread.new do
      sleep 0.05
      main.raise Interrupt
    end

    assert_nil Rgpio.pause
  end

  private

  def request_for(device)
    device.instance_variable_get(:@request)
  end

  # A stepper with a delay short enough to keep the tests quick.
  def new_stepper(pins: [17, 18, 27, 22], steps_per_rev: 4096, delay: 0.000_01, **)
    Rgpio::StepperMotor.new(pins: pins, steps_per_rev: steps_per_rev, delay: delay, chip: @chip, **)
  end

  # Writes to a Motor's lines as [forward, backward] 0/1 patterns.
  def motor_patterns(motor)
    request_for(motor.instance_variable_get(:@lines)).batch_writes.map do |levels|
      [levels.fetch(2), levels.fetch(14)].map { |level| level == :active ? 1 : 0 }
    end
  end

  # Coil writes of a stepper as 0/1 patterns in pin order, one per write.
  def coil_patterns(motor)
    coils = motor.instance_variable_get(:@coils)
    request_for(coils).batch_writes.map do |levels|
      coils.gpios.map { |gpio| levels.fetch(gpio) == :active ? 1 : 0 }
    end
  end

  # An encoder resting with both phases high, as a KY-040 does.
  def new_encoder(**)
    @chip.initial_values = { 17 => :active, 18 => :active }
    Rgpio::RotaryEncoder.new(a: 17, b: 18, chip: @chip, **)
  end

  # Build an encoder, run the block against it, and close it.
  def with_encoder(**)
    encoder = new_encoder(**)
    yield encoder if block_given?
    encoder
  ensure
    encoder&.close
  end

  # Edge events that move the phases from rest (both high) through +states+.
  def events_for(states, from: [1, 1])
    states.each_with_index.map do |state, i|
      previous = i.zero? ? from : states[i - 1]
      line = state[0] == previous[0] && state != previous ? 1 : 0
      { offset: [17, 18][line], type: state[line] == 1 ? :rising : :falling, timestamp_ns: i }
    end
  end

  # Feed edges straight to the decoder, bypassing the watcher thread so the
  # count can be checked without waiting on it.
  def turn(encoder, states)
    from = encoder.instance_variable_get(:@state)
    events_for(states, from: [from >> 1, from & 1]).each { |event| encoder.send(:handle, event) }
  end
end
