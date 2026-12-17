module Rgpio
  # Several GPIO lines driven as outputs through one kernel line request, so
  # that a write to all of them is a single ioctl.
  #
  #   group = Rgpio::OutputGroup.new([17, 18, 27, 22])
  #   group.value = [1, 1, 0, 0]   # 17 and 18 high, 27 and 22 low
  #   group.value                  # => [true, true, false, false]
  #   group.bits = 0b0011          # the same: bit 0 is the first line, 17
  #   group.off                    # every line low
  #   group.close
  #
  # One ioctl means no other write to these lines can land in the middle, not
  # that they all change on the same clock edge: a GPIO driver without its own
  # multi-line write has the kernel set the lines one after another. Code that
  # must never have two lines high together should still drop one before
  # raising the other.
  #
  # Bit i of #bits is the i-th line as given, which is also how the kernel
  # numbers the lines of a request.
  class OutputGroup < Device
    # @param gpios         [Array<Integer>] GPIO line offsets (BCM numbering),
    #                      in the order #value and #bits use
    # @param active_low    [Boolean] when true, an active level drives a line low
    # @param initial_value [Boolean] level to drive on every line as soon as the
    #                      lines are claimed
    # @param chip          [Chip, nil] chip to share, or nil to open one
    # @param consumer      [String] name shown in the kernel's request list
    def initialize(gpios, active_low: false, initial_value: false, chip: nil, consumer: "rgpio")
      gpios = validate_gpios(gpios)
      super(chip: chip)
      @gpios = gpios
      @request = @chip.request_lines(
        offsets: gpios,
        direction: :output,
        active_low: active_low,
        initial_value: initial_value ? :active : :inactive,
        consumer: consumer
      )
    end

    # @return [Array<Integer>] the GPIO line offsets, in order
    attr_reader :gpios

    # @return [Integer] the number of lines in the group
    def size
      @gpios.size
    end

    # @return [Array<Boolean>] true for each line at its active level, in order
    def value
      levels = @request.get_values(@gpios)
      @gpios.map { |gpio| levels.fetch(gpio) == :active }
    end

    # Set every line in one write.
    #
    # @param levels [Array<Boolean, Integer>] one level per line, in order:
    #               true / 1 for active, false / 0 for inactive
    # @raise [ArgumentError] when the size does not match or a level is unknown
    def value=(levels)
      unless levels.is_a?(Array) && levels.size == size
        raise ArgumentError, "value must be an Array of #{size} levels, got #{levels.inspect}"
      end

      write(@gpios.zip(levels).to_h { |gpio, level| [gpio, state_for(level)] })
    end

    # @return [Integer] the active lines as a bit mask, bit 0 for the first line
    def bits
      value.each_with_index.sum { |active, i| active ? 1 << i : 0 }
    end

    # Set every line from a bit mask in one write.
    #
    # @param mask [Integer] bit i sets the i-th line; 0 to 2**size - 1
    # @raise [ArgumentError] when mask is not an Integer in range
    def bits=(mask)
      unless mask.is_a?(Integer) && mask.between?(0, (1 << size) - 1)
        raise ArgumentError, "bits must be an Integer from 0 to #{(1 << size) - 1}, got #{mask.inspect}"
      end

      write(@gpios.each_with_index.to_h { |gpio, i| [gpio, mask[i] == 1 ? :active : :inactive] })
    end

    # Drive every line active.
    def on
      write(@gpios.to_h { |gpio| [gpio, :active] })
    end

    # Drive every line inactive.
    def off
      write(@gpios.to_h { |gpio| [gpio, :inactive] })
    end

    # Invert every line in one write.
    def toggle
      self.value = value.map(&:!)
    end

    private

    def write(levels)
      assert_open!
      @request.set_values(levels)
      nil
    end

    def validate_gpios(gpios)
      unless gpios.is_a?(Array) && !gpios.empty? && gpios.all?(Integer)
        raise ArgumentError, "gpios must be a non-empty Array of Integers, got #{gpios.inspect}"
      end
      raise ArgumentError, "gpios must not repeat a line, got #{gpios.inspect}" unless gpios.uniq.size == gpios.size

      gpios.dup.freeze
    end

    def state_for(level)
      case level
      when true, 1 then :active
      when false, 0 then :inactive
      else raise ArgumentError, "Unknown level: #{level.inspect} (expected true, false, 1 or 0)"
      end
    end

    def release_lines
      @request.release
    end
  end
end
