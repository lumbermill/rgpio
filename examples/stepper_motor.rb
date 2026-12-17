#!/usr/bin/env ruby

# Turn a 28BYJ-48 stepper motor with Rgpio::StepperMotor through a ULN2003
# driver board.
#
# Wiring (ULN2003 board):
#   +  (5-12 V) -- 5 V (pin 2); the motor draws ~240 mA, so use a separate
#                  supply if the Pi's 5 V rail sags
#   -           -- GND (pin 6), shared with the supply if separate
#   IN1         -- GPIO17
#   IN2         -- GPIO18
#   IN3         -- GPIO27
#   IN4         -- GPIO22
#
# Run:
#   ruby examples/stepper_motor.rb [half_step|full_step|wave]
#
# Put a mark on the shaft: each move below should bring it back to the mark.

require_relative "../lib/rgpio"

mode = (ARGV.first || "half_step").to_sym

# 28BYJ-48: 32 full steps per motor revolution, through gearing sold as 64:1
# but on most units 63.68395:1 (32/9 x 22/11 x 26/9 x 31/10), which makes one
# output-shaft revolution 2037.9 full steps or 4075.8 half steps. If the mark
# drifts forward by about 1.8 degrees per revolution in the five-revolution
# test below, your unit really is 64:1: set GEAR_RATIO to 64.
GEAR_RATIO = 63.68395
steps_per_rev = 32 * GEAR_RATIO * (mode == :half_step ? 2 : 1)

Rgpio::StepperMotor.open(pins: [17, 18, 27, 22], mode: mode, steps_per_rev: steps_per_rev) do |motor|
  puts "#{mode}: #{steps_per_rev.round(1)} steps per revolution"

  # rotate, not step: a revolution is not a whole number of steps.
  puts "one revolution forward"
  motor.rotate(360)
  sleep 1

  puts "one revolution back"
  motor.rotate(-360)
  sleep 1

  puts "four quarter turns"
  4.times do
    motor.rotate(90)
    sleep 0.5
  end
  puts "position #{motor.position} steps, #{motor.angle.round(1)} degrees"
  sleep 1

  puts "five revolutions: the mark should come back to the same place"
  motor.rotate(5 * 360)
  puts "position #{motor.position} steps, #{motor.angle.round(1)} degrees"

  puts "coils off for 3 s: the shaft should turn by hand"
  motor.off
  sleep 3
rescue Interrupt
  puts "\nStopping."
end
