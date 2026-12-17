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
# 28BYJ-48: 32 steps per motor revolution, geared about 64:1.
steps_per_rev = mode == :half_step ? 4096 : 2048

Rgpio::StepperMotor.open(pins: [17, 18, 27, 22], mode: mode, steps_per_rev: steps_per_rev) do |motor|
  puts "#{mode}: one revolution forward"
  motor.step(steps_per_rev)
  sleep 1

  puts "one revolution back"
  motor.step(-steps_per_rev)
  sleep 1

  puts "four quarter turns"
  4.times do
    motor.rotate(90)
    sleep 0.5
  end
  puts "position #{motor.position} steps, #{motor.angle.round(1)} degrees"

  puts "coils off for 3 s: the shaft should turn by hand"
  motor.off
  sleep 3
rescue Interrupt
  puts "\nStopping."
end
