# rgpio — Development Plan

This document tracks **unconfirmed plans, in-progress work, and caveats** that
are not yet settled specification. Anything documented in [README.md](README.md)
or [docs/guide.md](docs/guide.md) is considered confirmed and supported;
anything here is subject to change.

## Roadmap

| Phase | Scope | Status |
|---|---|---|
| **1** | Pi 5: GPIO I/O + hardware PWM | ✅ Done — verified on Pi 5 hardware |
| **2** | Auto-detect header gpiochip by label; Pi 4 / Pi Zero support | 🟢 Pi 4 GPIO + PWM verified (Trixie); Pi Zero W GPIO, SPI and I2C verified (most device classes pending) |
| **3** | High-level API (`LED`, `Button`, `PWMLED`, `Servo`, …) | 🟢 3a–3d and 3f verified on Pi 5 (`MotionSensor` deferred; camera and distance-sensor class dropped) |

## Multi-board support — validation status

The chip auto-detection selects the 40-pin header controller by SoC label
(`pinctrl-rp1` → Pi 5, `pinctrl-bcm2711` → Pi 4/400, `pinctrl-bcm2835` →
Pi Zero / 1 / 2 / 3). The selection logic is unit-tested and works on Pi 5.

**Validated on real hardware:**

- Pi 4 GPIO via libgpiod (Model B Rev 1.2, Trixie, libgpiod 2.2.1, Ruby 3.3.8 —
  `raspi26.local`): header auto-detect → `gpiochip0 [pinctrl-bcm2711]` (58 lines),
  single + batch `get_value(s)` / `set_value(s)` (bias reads and output
  round-trip), and the edge-event API. Full suite (47) green on 3.3.8.
  Verified 2026-09-05.
- Pi 5 device API (`LED` / `Button` / `Motor`, Trixie): LED blink on GPIO4,
  `Button` press/release with the default pull-down bias and 5 ms debounce, and
  `Motor` forward/backward through a DRV8835 on GPIO2/GPIO14. `active_low: true`
  on `Button` inverts the callbacks too, settling the edge-polarity question:
  the kernel does report edges in logical terms, as `InputDevice` assumed.
  Verified 2026-09-18.
- Pi 5 I2C bus layer (`Rgpio::I2C`, Trixie): read the 128-byte EDID of the
  HDMI DDC EEPROM (`/dev/i2c-13`, address 0x50) with a valid checksum, both as
  separate write + read and as a `write_read` repeated-START transfer, with the
  two agreeing byte for byte. A bus with nothing at the address reports
  `Errno::EREMOTEIO` rather than hanging. This exercises the `i2c_msg` /
  `i2c_rdwr_ioctl_data` packing, which is where a mistake would corrupt
  transfers silently. Verified 2026-09-23.
- Pi 5 I2C devices (`ADT7410` + `ST7032`, Trixie, header bus `/dev/i2c-1`): both
  modules on one bus (0x48 and 0x3e, one `I2C` object each) with no contention.
  ADT7410: ID register 0xcb, room temperature in 0.0625 degC steps in 13-bit
  mode, 0.0078 degC steps in 16-bit mode, and switching resolution at runtime.
  ST7032 on an AQM0802 (8x2): both rows legible at the 3.3 V defaults
  (`contrast: 0x20`, booster on) with no adjustment needed, `move_to` addressing
  each row, and in-place overwrite. Verified 2026-09-27.
- Pi 5 pin held by I2C (`raspi25`, kernel 6.18.50+rpt-rpi-2712, I2C enabled
  with `raspi-config nonint do_i2c 0`): `RGBLED.new(red: 2, green: 3,
  blue: 4)` fails with `Errno::EINVAL` whose message names GPIO2 as reserved
  by the kernel, and `Chip#line_info` reports GPIO2 as `used: true,
  consumer: nil` and the free GPIO4 as `used: false`.
  Verified 2026-10-29.
- Pi 5 software PWM accuracy (`Rgpio::SoftwarePWM`, Trixie): measured with a
  jumper from GPIO23 to GPIO24 and the kernel's own edge timestamps
  (`examples/pwm_jitter.rb`; the generator runs in a forked process so it does
  not share a GVL with the measuring loop). At 50 Hz / 1500 us — a servo's centre
  position — the pulse came out at 1504.9 us mean, **6.2 us standard deviation**,
  4.7 us median error, 27 us p99, over three runs that agreed to within 0.5 us of
  mean. At 100 Hz / duty 0.5 the pulse held 5007.7 us with 4.9 us sd. No dropped
  cycles in any run. CPU cost of the generating thread: 2.7% of one core at
  50 Hz, 5.3% at 100 Hz, 4.3% at 1 kHz (the spin cap keeps the high frequency
  cheap). Verified 2026-09-27.
- Pi 5 gpiozero comparison, same wiring and same measurement: gpiozero's
  `PWMOutputDevice` at 50 Hz / duty 0.075 produced a **1424 us** pulse (82 us
  median error) and quantises duty to whole percent — 0.070, 0.075 and 0.079 all
  came out at ~1410-1424 us and 0.080 jumped to 1621 us, i.e. **200 us steps** on
  a 20 ms frame. Its cause is in gpiozero, not lgpio: the lgpio pin driver passes
  `int(value * 100)`. A 180-degree servo therefore has about ten reachable
  positions under Python on a Pi 5, against continuous positioning here. At
  100 Hz / duty 0.5 (where 50% is exactly representable) the two are equivalent
  (2.5 us vs 2.9 us median error). Verified 2026-09-27.
- Pi 5 PWM device classes (`Servo`, `PWMLED`, `RGBLED`, Trixie): verified against
  the same GPIO23-to-GPIO24 loopback, which measures the waveform the classes
  actually put on the line rather than trusting the arithmetic. `Servo` value
  -1.0/0.0/+1.0 produced 1004.8/1505.2/2004.6 us, `angle = 45` produced 1756.6 us,
  a 500..2500 us range produced 504.2 us at its minimum, and `detach` produced no
  edges at all. `PWMLED` value 0.25/0.50/0.75 produced 25.1/50.1/75.1% duty,
  `active_low: true` inverted it, and 400 Hz framed correctly. `RGBLED` set one
  channel to 0.6 while its other two threads ran, and that channel measured 60.1%.
  Every reading sat 4-8 us above target, the constant offset noted below.
  Verified 2026-09-27. The parts themselves followed on 2026-09-28: an LED faded
  smoothly and held each fixed level without flicker down to 5% duty, an RGB LED
  showed every named colour correctly once balanced, and a servo swept
  continuously by angle — the step-free sweep being exactly what Python cannot do
  here — with `detach` releasing the horn.
- Pi 5 SPI bus layer (`Rgpio::SPI`, Trixie, `/dev/spidev0.0`): verified with a
  jumper from GPIO10 (MOSI, pin 19) to GPIO9 (MISO, pin 21), which makes every
  byte sent come straight back — the data path cannot be confirmed without it,
  since an unconnected MISO reads 0x00 whether the implementation is right or
  wrong. A six-byte pattern, 64 bytes, a single byte and a String argument all
  came back identical, at 100 kHz, 1, 4, 16 and 32 MHz, in all four SPI modes;
  `read` clocked zeros out and `write` reported the byte count. Verified
  2026-09-28.
- Pi 5 `MCP3208` (Trixie, CE0, 1 MHz, VREF 3.3 V, 10 kohm potentiometer on CH0):
  a full sweep of the knob covered all sixteen sixteenths of the code range,
  1..3929 with 245 distinct values out of 550 samples — the top end short of 4095
  only because the knob stopped short of its travel. Repeated reads of a still
  input scattered by 0.42 LSB (0.34 mV), and the reading did not move between
  100 kHz and 2 MHz. Absolute ends confirmed by wiring CH1 to 3.3 V and CH2 to
  ground: CH1 reached code **4095** (mean 4090.1, sd 7.0) and CH2 read 0..1 (mean
  1.00, an offset of about 1 LSB or 0.8 mV). Neither mean sits exactly on its end
  code, and that is arithmetic rather than error — with the input at the same
  potential as VREF, noise can only move a sample downwards, so the distribution
  is clipped and its mean must fall short. A potentiometer's wiper is a
  high-impedance source and reads noisier than a rail: 27 LSB against 7.
  Verified 2026-09-29.
- Pi Zero W GPIO (Rev 1.1, ARMv6, Trixie, kernel 6.18, libgpiod 2.2.1, Ruby
  3.3.7 — `raspi27.local`): header auto-detect → `gpiochip0 [pinctrl-bcm2835]`
  (54 lines; listed twice, as on Pi 4), unit suite green, and the loopback
  tests (`RGPIO_LOOPBACK=23:24`) 14/14 on every run (seven before the ioctl
  change, three after). Bit order of the value
  ioctls checked against `pinctrl get` with a request in non-sorted order
  (27, 22, 17), and `active_low` applied by the kernel. Verified 2026-11-18.
- Pi Zero W `SoftwarePWM` (same board, 50 Hz / 1500 us, observed with
  `gpiomon` at nice 19): median pulse +30 us, but GC pauses (minor 3 ms, major
  40 ms on this CPU) put several-millisecond outliers in every 5 s run; with
  `chrt -f 50` and `GC.disable` the spread is 5-6 us with ~1 isolated 1 ms
  outlier per run, cause unknown. Costs on this board: `clock_gettime` 15 us,
  a fiddle call ~90 us, `set_value` 35 us (158 us before the ioctl change). 32-bit
  Ruby has no flonum, so the PWM loop allocates ~28 objects per cycle (6 on Pi
  5). 1 kHz takes 55% of the core. Measured 2026-11-18.
- Pi Zero W SPI bus layer (`/dev/spidev0.0`, MOSI-to-MISO jumper, pin 19 to
  pin 21): a six-byte pattern, 64 bytes, one byte and a String came back
  identical at 100 kHz, 1, 4, 16 and 32 MHz in all four modes, and a
  4096-byte (spidev `bufsiz`) transfer at 8 MHz; the 32-bit build packs the
  `spi_ioc_transfer` correctly. Verified 2026-11-18.
- Pi Zero W I2C (`/dev/i2c-1`, came up without a reboot): `ADT7410` (ID 0xcb,
  room temperature in 13- and 16-bit modes) and `ST7032` on an AQM0802
  (`examples/lcd_thermometer.rb`, read by eye) on one bus, so the 32-bit
  `i2c_msg` / `I2C_RDWR` packing carries real data. An address nobody
  acknowledges gives `Errno::EIO` from write and read, and `EIO` or
  `EREMOTEIO` from `write_read` (Pi 5: always `EREMOTEIO`). A plain `read`
  after a separate `write([reg])` always returns the ADT7410's register 0x00
  (temperature), while `write_read` returns the pointed register (0x0b → 0xcb,
  0x04 → 0x20 0x00). A fresh ADT7410 did exactly the same as one that had
  just survived a reversed supply, so it is not damage, and a Pi 5 (RP1
  controller) gives the identical table, so it is the ADT7410 itself: after a
  STOP its pointer reads as the temperature register. Registers other than
  0x00 need the repeated START of `write_read`, which the driver uses.
  Verified 2026-11-18.
- Pi Zero W `Servo` (GPIO4, `examples/servo.rb`, by eye): centres, reaches
  both ends and sweeps smoothly by angle with pulses from the child process;
  it trembles slightly while holding. Behind that, over 60 s runs at 50 Hz / 1500 us
  with a main loop computing an angle every 20 ms: thread 9-10 pulses a minute
  more than 1 ms off (worst 6.8-14.2 ms), child process 3-6 (worst 1.5-7.9 ms).
  A shorter EEVDF time slice for the child (`sched_setattr`, `sched_runtime`
  0.1 ms, allowed unprivileged on 6.12+) made no measurable difference and was
  dropped. A main program that keeps the core busy defeats both modes.
  Verified 2026-11-18.
- Pi 4 hardware PWM (Model B Rev 1.5, Bookworm — `raspi24.local`): board
  detection → `:pi4`, chip detection (`fe20c000`, `npwm == 2`), `GPIO18 →
  channel 0`, full export/frequency/duty round-trip. Verified 2026-08-27.

- Pi Zero W hardware PWM (`raspi27.local`, Trixie, with
  `dtoverlay=pwm-2chan,pin=12,func=4,pin2=13,func2=4` under `[all]`): board
  detection → `:pi_zero`, chip `pwmchip0` at `2020c000` (`npwm == 2`), GPIO12
  → channel 0. The PWM clock came up at 50 MHz on its own, despite the overlay
  README's note that it "must have been enabled and configured by other
  means". 50 Hz / 1500 us over 3000 pulses (kernel edge timestamps on GPIO24):
  pulse mean 1502.3 us, sd 4.2 us, worst 51 us off; period sd 3.3 us; none
  more than 1 ms off, against 3-6 a minute from `SoftwarePWM`. The spread is
  the measuring side's interrupt latency on the one core, not the waveform.
  Verified 2026-11-18.

**Not yet validated on real hardware:**

- Pi Zero W device classes other than `Servo` (`LED`, `Button`, `PWMLED`,
  `RGBLED`, …) and `MCP3208`; Pi Zero 2 W and Pi 1. The
  `i2c_msg` struct layout is 32-bit-aware (the buffer pointer sits at offset 8
  either way) but has only been exercised on aarch64.
- Pi Zero W: hardware PWM on GPIO13 (channel 1) has only been seen toggling
  through `pinctrl`; GPIO12 is the one measured (see above).
- `Rgpio::ST7032` on a 16-column AQM1602, and on a 5 V module (`booster: false`);
  only the 8x2 AQM0802 at 3.3 V has been on the bus.
- `Rgpio::ADT7410` below 0 degC — the negative branch of the conversion is
  unit-tested against the datasheet's codes but has never come off real silicon.
- `MotionSensor` — deferred, see Phase 3 below.

Until validated, treat Pi 1, Pi Zero 2 W, and buses on the Pi Zero W as best-effort.

## Planned API additions (current gem)

These extend the existing `Rgpio::*` classes and are candidates before `0.1.0`
is published:

- _(none pending — see Done below)_

### Done

- ~~**Pi 4 hardware-PWM mapping**~~ — board-aware `HardwarePWM`: `detect_board`
  reads `/proc/device-tree/model`; `.new(gpio:, board:)` selects the channel per
  board (Pi 4: `GPIO12/18 → 0`, `GPIO13/19 → 1`; chip at `fe20c000`, `npwm == 2`).
  Verified on a real Pi 4 (2026-08-27). Now confirmed spec — see the guide.
- ~~**Batch multi-line I/O**~~ — `LineRequest#get_values` / `#set_values` via
  `gpiod_line_request_get_values_subset` / `set_values_subset`. Verified on Pi 5
  hardware (atomic reads/writes and subset addressing). Now confirmed spec — see
  docs/guide.md.
- ~~**Graceful libgpiod v1 handling**~~ — `require "rgpio"` used to crash when
  only libgpiod 1.x was present (e.g. Bookworm's `libgpiod.so.2`). The loader now
  probes for a v2 symbol and reports `Rgpio.available? == false` instead. Found
  and fixed while validating PWM on the Bookworm Pi 4.

## Phase 3 — high-level API

A gpiozero-style convenience layer on top of the low-level classes. The goal is
concrete: port every `gpiozero` / `RPi.GPIO` sample in 実践課題3 of
*Dive into Raspberry Pi 2026* (<https://lmlab.net/books/2601_raspi/>) to Ruby,
ship each one as an `examples/` script, and verify it on real hardware. The
examples are named after what they demonstrate rather than after the book's
Python filenames, so they stand on their own for anyone reading the gem.

**Settled decisions**

- **One gem, not two.** The device layer lives in `lib/rgpio/devices/` but keeps
  the `Rgpio::` namespace, so `require "rgpio"` is all a reader needs. It adds
  no dependencies, so bundling costs nothing, and splitting later is a directory
  move. A separate gem would buy independent release cycles — worth little for a
  single maintainer — at the cost of version-range bookkeeping and a two-gem
  install for the book's readers.
- **Low-level classes stay faithful; devices choose for the caller.** The
  classes directly under `lib/rgpio/` (`Chip`, `HardwarePWM`, `SoftwarePWM`,
  ...) wrap one kernel interface each and decide nothing on their own. The
  device classes under `lib/rgpio/devices/` hide as much of that as they can.
- **PWM devices pick the channel from the pin** (revised 2026-11-18, replacing
  "software by default, hardware opt-in" of 2026-09-27). `pwm: :auto` is the
  default: on GPIO12/13/18/19 a line the kernel holds — a `dtoverlay` has
  routed it to the PWM peripheral — gets `HardwarePWM`, and a free line gets
  `SoftwarePWM` with a one-time warning naming the overlay that would make it
  hardware. Choosing one of those pins is taken as asking for hardware PWM.
  The decision rests on the line, not on whether a PWM chip exists: with
  `pwm-2chan` on 18/19, a request for GPIO12 finds the chip, exports channel 0
  and outputs nothing on a Pi 5 — and on a Pi 4 / Zero, where 12 and 18 share
  channel 0, drives GPIO18 instead. Each choice is also the only one that can
  work: a line the kernel holds cannot be requested for software PWM, and a
  free one is not connected to the peripheral. `pwm: :software` and
  `pwm: :hardware` force one (`:software` also silences the warning). Software
  PWM needs no configuration and drives any line, so every other pin, and
  every pin without an overlay, keeps working — an `RGBLED` too, which needs
  three lines where the stock overlays route at most two. What gpiozero does,
  for the record: everything goes through `lgpio.tx_pwm`, which its own docs
  call "software timed PWM" — it never touches the kernel PWM interface.
- **Callbacks over blocks, dispatched from one watcher thread per device.**
  `button.when_pressed { ... }` rather than gpiozero's attribute assignment.
  The thread blocks in `read_edge_events` with a finite timeout so `#close` can
  stop it; fiddle releases the GVL during the call, so the main thread stays
  responsive. `Rgpio.pause` stands in for Python's `signal.pause()`.

**Staging**

| Stage | Scope | Book sections | Status |
|---|---|---|---|
| 3a | `LED` / `Button` / `Motor` / `Rgpio.pause` | LED点滅, スイッチ, モータードライバ | ✅ verified on Pi 5 — confirmed spec, see the guide |
| 3a′ | `MotionSensor` | モーションセンサ | ⏸ written + unit-tested, hardware verification deferred |
| 3a″ | `RotaryEncoder` | ロータリーエンコーダー (new section) | ✅ verified on Pi 5 — confirmed spec, see the guide |
| 3f | `ILI9341` TFT + `XPT2046` touch over `SPI` | タッチパネル付きTFT液晶 (candidate section) | ✅ verified on Pi 5 — confirmed spec, see the guide |
| 3b | `Rgpio::I2C` + ADT7410 / ST7032 examples | 温度センサ, LCD | ✅ verified on Pi 5 — confirmed spec, see the guide |
| 3c | `Servo` / `PWMLED` / `RGBLED` over `SoftwarePWM` or `HardwarePWM` (`pwm: :auto`) | サーボ, フルカラーLED | ✅ verified on Pi 5 — confirmed spec, see the guide |
| 3d | `Rgpio::SPI` + `MCP3208` | ADコンバータ | ✅ verified on Pi 5 — confirmed spec, see the guide |
| 3g | `OutputGroup` + `StepperMotor`, `Motor` moved onto `OutputGroup` | ステッピングモータ (candidate section), モータードライバ (re-check) | ✅ verified on a Pi — confirmed spec, see the guide (`Motor` re-checked with LEDs, not yet on the DRV8835) |
| — | ~~Distance sensor class (Sharp GP2Y0A21YK0F)~~ | 測距センサ | ✂️ out of scope — an analog sensor read through `MCP3208`; the book thresholds `voltage` directly, so no gem class is needed |
| — | ~~Camera examples shelling out to `rpicam-still`~~ | モーション+撮影 | ✂️ out of scope — not GPIO; `rpicam-still` needs no gem code |

I2C and SPI need no libgpiod: they are `ioctl` calls on `/dev/i2c-N` and
`/dev/spidevN.M`, so they stay dependency-free like the sysfs PWM code.

**Phase 3b notes**

- `Rgpio::I2C` is one object per address: `I2C.new(address:, bus: 1)` claims the
  address with the `I2C_SLAVE` ioctl and keeps the file open. Two devices on one
  bus (the sensor at 0x48 and the display at 0x3e) are therefore two `I2C`
  objects, not a shared one — that is what the kernel interface models, and it
  keeps `write`/`read` free of an address argument.
- `write_read` issues a repeated START through `I2C_RDWR` rather than a write
  followed by a separate read. Both work for the ADT7410, but only the former is
  safe if another master shares the bus.
- No SMBus (`I2C_SMBUS`) layer: the ioctl only reaches adapters that implement
  the SMBus subset, and plain I2C transfers cover every device in the book.
- No bus scan (`i2cdetect`-style) yet. A scan has to guess between a quick-write
  and a read probe per address, and probing write-only devices can change their
  state; `i2cdetect -y 1` already does it safely from the shell.
- Redrawing with `clear` once a second visibly flickers on these panels, because
  the clear blanks the row for as long as the next transfer takes. The examples
  write the label once and then overwrite the value in place, padded to the row
  width. Found while verifying on the AQM0802.
- `ST7032#print` drops text that would run past the last column instead of
  wrapping, because the controller's DDRAM addresses are not contiguous between
  rows — an overrun scatters characters into invisible addresses rather than
  continuing on the next line.
- Contrast is the one setting that cannot be read back, and a wrong value looks
  exactly like a dead panel. 0x20 with the booster on is the 3.3 V default; the
  5 V panels want roughly 0x28 with the booster off.

**Phase 3c notes**

- `SoftwarePWM` sleeps until shortly before each edge and then spins. The spin is
  what makes it usable: with `spin_us: 0`, a 50 Hz 1500 us pulse spread over
  72..6756 us (386 us sd) — a servo would visibly slam around. 300 us of spin
  brought that to 6 us sd; 1000 us was no better. The spin is capped at 5% of the
  period per edge so a high frequency cannot turn the thread into a busy loop.
- Two accuracy bugs, both found by measuring and both worth remembering:
  re-reading the frequency/duty under the mutex *between* the deadline and the
  rising edge charged that work to the pulse, and timing the high phase from the
  nominal deadline charged it the wake-up overshoot too (15 us of every pulse).
  The high phase is now timed from a clock read taken just before the rising
  edge's `set_value`, and a **write of the level the line already holds** goes
  out before that read: the first call after waking from the long low phase is
  slow and erratic, and paying it in advance leaves the real edge on a warm path.
  That one line took the spread from 20 us to 6 us.
- Remaining bias is +5 us (pulse slightly long), stable run to run. On a
  180-degree servo that is 0.4 degrees, and a constant offset is what the
  per-servo `min_pulse_us` / `max_pulse_us` calibration absorbs anyway.
- Spread depends on what else the machine is doing: the same configuration
  measured 6 us sd on an idle box and 30 us sd with an editor indexing in the
  background. Ruby cannot do better — while the main thread holds the GVL, the
  generating thread cannot wake. Python has the same limitation with the GIL.
- `RGBLED` runs three `SoftwarePWM` channels, so three generating threads
  that each spin. One thread multiplexing three lines with batch `set_values`
  would be cheaper and is the obvious optimisation if it proves necessary; for
  LEDs the edge placement is invisible, so it has not been.

**Phase 3c findings on real parts**

- An RGB LED's white is tinted unless the channels are scaled. On the LED used
  for verification (common cathode, 330 ohm on each channel, 3.3 V) white read as
  bluish and `balance: [1.0, 0.8, 0.8]` corrected it — **red was the weak
  channel**, despite carrying the most current: 1.3 V of headroom over its ~1.9 V
  drop against 0.2-0.3 V over green's and blue's ~3.1 V, so roughly 3.9 mA against
  0.9 mA. Modern InGaN green and blue dies are efficient enough per mA, and the
  eye sensitive enough around 555 nm, to overturn a 4x current difference.
- Doing that correction with resistors instead would mean raising green's and
  blue's, and it is the worse tool: PWM removes time rather than current, so each
  die keeps its rated current and therefore its efficiency and wavelength, while
  running an InGaN die at a fraction of its current shifts the colour slightly.
  The scale factor also travels with the code. `balance:` is per-part, so the gem
  defaults to no correction and `examples/rgb_balance.rb` finds the value by eye.

**Phase 3d notes**

- `Rgpio::SPI` builds its ioctl numbers from the encoding rather than writing
  them out (`ioctl_number(direction, request, size)`), and the unit tests assert
  the results against the values in `<linux/spi/spidev.h>`. The struct is exactly
  32 bytes and the header promises the same layout in 32- and 64-bit userspace,
  so unlike `i2c_msg` there is nothing architecture-dependent to get wrong. Its
  two buffer fields are `__u64` even on a 32-bit system, so they pack as "Q",
  never "J".
- Every SPI transfer is full duplex, so `#transfer` answers with as many bytes as
  it was given, and `#write` / `#read` are that transfer with one direction
  ignored. There is no equivalent of I2C's repeated-START question.
- On this Pi 5, `/dev/spidev0.0` and `0.1` are the header bus and `/dev/spidev10.0`
  is something else entirely; GPIO8 (CE0) shows as a plain output held high
  because the driver manages chip select as a GPIO. Both are normal.
- **Clock rate is a correctness question for the MCP3208, not just a speed one.**
  The datasheet allows 1 MHz at 2.7 V and 2 MHz at 5 V; clocked faster than its
  sampling rate the part returns plausible, wrong numbers. The default is 1 MHz,
  inside the envelope for the 3.3 V supply the Pi gives it. **Measured** with CH1
  tied to 3.3 V: the mean code held at 4086-4087 from 100 kHz through 2 MHz and
  dropped to 4077 at 4 MHz — a 9 LSB droop, the datasheet limit becoming visible,
  and exactly the kind of error that looks like a plausible reading.
- The MCP3204 is the same protocol with four channels, so `channels: 4` covers it.
  The MCP3008 is *not* — it is 10-bit with a different command byte — and is not
  implemented, since no book sample needs it.

**Open questions**

- The book's switch is wired to 3.3 V, so `Button` defaults to a pull-**down**
  bias, unlike gpiozero's pull-up default. That wiring is confirmed on hardware;
  what is left is to cross-check the book's circuit diagram before it is revised.
- `RotaryEncoder` is for a new 実践課題3 section (turning a knob to drive a
  servo or the full-colour LED's brightness). Both phases share one request and
  one watcher thread, so their edges arrive in kernel order; the phase state is
  rebuilt from each edge's type rather than re-read, and a step is counted when
  the phases return to rest after a net four Gray-code transitions (one detent,
  as gpiozero counts). Bounce cancels itself out. The watcher starts in the
  constructor, not on the first callback, so `steps` counts without one.
  Callbacks fire on every detent, including at a `max_steps` bound where
  `steps` does not move. No kernel debounce by default (`debounce_us:` is
  there); the shaft switch is left to `Button`. Verified on Pi 5 (2026-10-02)
  with an Alps EC12E2420801 (24 detents, 24 pulses per turn, no switch) on a
  DIP adapter board — A/C/B, C to GND, internal pull-ups: one callback per
  detent turning slowly, no lost steps turning fast, A-before-B is clockwise
  with A on GPIO17, the count stops at ±16 and `wrap: true` carries on from
  the other end — all with no `debounce_us`. A KY-040 module has not been on the bench; it is the same
  signal behind on-board pull-ups.
- `ILI9341` / `XPT2046` (3f) are for a possible section on the 2.8" SPI TFT
  with touch, as the graphic step after `ST7032`. Decisions taken:
  - **User-space SPI, not a kernel driver.** `dtoverlay=mipi-dbi-spi` / fbtft
    would make it a framebuffer or DRM device — a desktop target, but a
    different way in from Ruby, and one more dtoverlay to set up. rgpio drives
    it over spidev with D/C and RESET as GPIO outputs.
  - **`SPI#send_bytes`** (new) sends any length tx-only, in messages of
    `SPI.max_transfer_size` (spidev's `bufsiz`, 4096 by default), reusing one
    buffer and unpacking nothing back. A full frame is 153,600 bytes, so ~38
    ioctls. Chip select drops between messages; the ILI9341 keeps writing RAM
    across that because the stream is keyed on RAMWR + D/C, not CS.
  - **Per-transfer clock.** spidev takes the speed in every message, so the
    display at 24 MHz on CE0 and the touch at 2 MHz on CE1 are simply two
    `SPI` objects; no switching is needed.
  - **Drawing is locked** (a Monitor), so a touch callback on the watcher thread
    can draw while the main thread does. Colours went to `Rgpio::RGB565` and
    text to `Font5x7::Drawing` (classic 5x7 ASCII font; anything else draws as a
    box), both reusable by another colour display. Opaque text renders a line to
    one buffer and blits it; transparent text is one rect per horizontal run.
  - **Touch:** median of 5 conversions, first one dropped; pressure is
    `z1 + 4095 - z2` against `threshold` (300). T_IRQ is optional: with it the
    watcher sleeps on a falling edge, without it it polls every 20 ms. While a
    touch is held the watcher polls for the release, then discards the edges
    the conversions themselves caused on PENIRQ. `when_touched` fires once per
    touch — a drawing app polls `#position` instead (see
    `examples/touch_paint.rb`); a `when_moved` can be added if a book sample
    wants it. Calibration is a 6-number affine map fitted by least squares from
    ≥3 touches (`XPT2046.calibration_from`), so swapped or mirrored axes need
    no flags; uncalibrated `#position` is the raw x/y.
  - Not done: reading from the display (SDO is left unconnected — on some boards
    it holds MISO and corrupts touch reads), hardware scrolling, images from
    files (`blit` takes RGB565 bytes; decoding PNG/JPEG would need a gem).
  - Still to check: the Pi 4 (different SPI clock dividers, so the 24 MHz
    default needs its own check there) and a 2.4" module.
  - **Clock, Pi 5 (ILITEK ILI9341 on jumper wires):** the default was 32 MHz
    and `examples/tft.rb` failed every run — the first red fill showed, then
    the panel went whitish and ignored the rest. 8, 16 and 24 MHz ran it
    cleanly. RP1's SPI takes 200 MHz divided by an even number, so 32 MHz is
    really 25 MHz (fill measured 52 ms, theory 49 ms) and 24 MHz is 20 MHz.
    Odd detail: a separate script doing several fills at 32 MHz passed, so the
    failure looks pattern-dependent (signal integrity) rather than a protocol
    bug. Default lowered to 24 MHz (20 MHz real).
  - **`:orange` is [255, 100, 0] (0xfb20), not HTML orange.** On the panel,
    255,165,0 looked yellow at every clock; side by side with 255,128,0 and
    255,100,0, the last read as orange.
  - **Verified on Pi 5:** init sequence, MADCTL with BGR (red fills red, no
    swap) and no `invert=` needed on this module; all four rotations put the
    origin top-left with text the right way round. A full-screen `fill` takes
    64–67 ms at the 24 MHz default (theory 61 ms at the real 20 MHz).
    `backlight_pwm: true` (software PWM, 100 Hz) dims cleanly through 1.0 /
    0.5 / 0.2 / 0.05 / 0.0 and fades without visible flicker, so there is no
    need for a hardware-PWM option on the backlight.
  - **XPT2046 threshold (Pi 5, T_IRQ on GPIO17):** untouched pressure reads
    3–74 (x 0, y 4095); a press, light or firm, reads 1186–2363 from the first
    sample, and x/y track a moving finger. The default threshold of 300 sits
    well clear of both, so it stays.
  - **Touch on Pi 5:** `examples/touch_paint.rb` calibrates in five touches
    (e.g. `[0.06617, 0.00033, -20.25155, 0.00035, -0.09042, 351.86323]`) and
    lands under the finger up to the edges; one touched/released pair per
    press, and no touches lost while the screen clears. Fast strokes leave
    gaps between dots, as expected from one dot per reading. Found there:
    stray dots and stray clears, because pressure was read once *after* x/y —
    a pen landing or lifting mid-read paired a valid pressure with the
    untouched x 0 / y 4095 (screen y about -18, inside the clear strip).
    `raw` now reads pressure before and after x/y and keeps the lower; the
    strays stopped.
- `wait_for_press` / `LED#blink` are deliberately not implemented yet — no book
  sample needs them.
- `Motor` has no speed control (it would need PWM on both lines); the book's
  sample only uses full-speed forward/backward.
- `MotionSensor` is **deferred**: the PIR modules on hand are an unreliable
  supply, so it is out of the 3a verification scope and stays out of the guide
  until a module can be tested end to end. The class, its unit tests and
  `examples/motion_sensor.rb` ship as they are. What testing did show:
  it reports every pulse the module emits, and the D-SUN (BISS0001)
  board used for verification false-triggers on 5 V rail noise often enough to
  be noticeable — 0.9 s pulses arriving with nothing moving. gpiozero smooths
  this with `queue_len`: a thread polls at `sample_rate` and `is_active`
  compares the windowed average against `threshold`, so isolated pulses fall
  below the bar. Porting that directly would replace the kernel edge watcher
  with a 10 Hz poll, a poor trade for a gem built on the character-device
  interface; the edge-driven equivalent is to re-read `value` a fixed delay
  after a rising edge and dispatch only if the line is still active.
  `debounce_us` cannot stand in for either: a spurious pulse is stable for its
  whole length, so any debounce long enough to drop it also drops real
  detections. Not implemented — decoupling the sensor (100 µF + 0.1 µF across
  VCC/GND) is the first fix, and no book sample needs the filtering.

**Phase 3g notes — `OutputGroup` / `StepperMotor`** (2026-12-17)

- `OutputGroup` is the device-layer face of a multi-line `LineRequest`: N output
  lines in one request, so `value = [1, 1, 0, 0]` is one `GPIO_V2_LINE_SET_VALUES`
  ioctl. Named "group", not "bus": in rgpio "bus" already means I2C/SPI.
  `value=` (an Array, as gpiozero's `LEDBoard.value`) and `bits=` (an Integer)
  both write every line; bit 0 is the first line, as the kernel numbers the
  lines of a request — `0b0011` is `[1, 1, 0, 0]`, not `0b1100`.
- One ioctl is not one clock edge. gpiolib falls back to setting lines one at a
  time when the GPIO driver has no `set_multiple`; whether pinctrl-rp1 and
  pinctrl-bcm2835 have one is **unchecked**. So the guide must promise "one
  write", not "simultaneous".
- `Motor` now claims both lines in one `OutputGroup` request instead of two
  `OutputDevice`s. Reversing still goes through a separate all-off write
  first (forward → [0, 0] → [0, 1]); starting from stop, or stopping, is a
  single write. Public API unchanged, but this re-opens the 3a verification:
  re-run `examples/motor.rb` on the DRV8835 with the stepper checks.
  Speed control (PWM on both lines) would replace the `OutputGroup` with two
  PWM channels, so this move is about one request per device, not the future.
- `StepperMotor` holds an `OutputGroup` of four lines, like `Motor` holds
  `OutputDevice`s. Modes `:half_step` (default), `:full_step`, `:wave`. The
  phase index survives between moves and across `#off`, so a resumed move
  does not jerk. `#off`, not `#release`: in rgpio `release` means handing the
  line request back to the kernel. `#close` turns the coils off first, since a
  released line keeps its last level and a held 28BYJ-48 runs hot.
- `#rotate` keeps the commanded angle (as a Rational) and moves to the nearest
  step to it, so rounding does not accumulate (360 × `rotate(1)` is one
  revolution); `#step` drops the owed fraction. `steps_per_rev` is in the
  chosen mode's steps and may be fractional (28BYJ-48 gearing ≈ 63.68:1).
- Timing is plain `sleep` against a monotonic schedule. A late step pushes the
  rest back rather than having them rushed (a step that comes too early is
  what a stepper misses; a late one only slows it); `CATCH_UP` (200 µs) only
  absorbs sleep overshoot so the schedule does not drift. Blocking by design —
  no background thread until something needs one.
- To verify on a Pi: `examples/motor.rb` (DRV8835) runs both ways as before;
  28BYJ-48 + ULN2003 with `examples/stepper_motor.rb` in all
  three modes (one revolution returns to the mark; `rotate(90)` ×4 likewise; five revolutions show whether the unit is 63.68:1 or truly 64:1 — about 1.8 degrees of drift per revolution if the ratio is wrong);
  the shortest `delay` that does not miss steps per mode; `#off` lets the shaft
  turn by hand; and, if a logic analyser is at hand, whether the four lines of
  one write change together (answers the `set_multiple` question above).
- **Pi results so far (2026-12-17)** — 28BYJ-48 5 V on a ULN2003 board (the
  IC's marking is unreadable apart from "03"), driven from the Pi's 5 V, no
  load on the shaft. `examples/stepper_motor.rb` (the 4096 / 2048-step
  version) ran in all three modes: one revolution back and forth and
  `rotate(90)` ×4 returned to the mark. Shortest `delay` that still kept
  every step, back and forth over one revolution:

  | Mode | Worked | Missed steps | Margin of the 0.002 default |
  |---|---|---|---|
  | `half_step` | 0.001 | 0.0008 | 2× |
  | `full_step` | 0.0016 | 0.0014 | 1.25× |
  | `wave` | 0.0018 | 0.0016 | 1.1× |

  Wave had almost no margin with nothing on the shaft, so the default delay
  is now per mode (`DEFAULT_DELAYS`): 0.002 for half step, 0.003 for full
  step and wave — 2×, 1.9× and 1.7× the shortest delay that worked. Full
  step and wave turn twice as far per step, so the longer delay fits them;
  one revolution still takes ~8 s in half step and ~6 s in the others.
  The guide should quote these as no-load figures.

  Then (same day): the updated example (63.68395:1) brought the mark back
  after five revolutions, so this unit is the 63.68:1 kind. `Motor` was
  re-checked with an LED on each of GPIO2 and GPIO14: `examples/motor.rb`
  lit them alternately. The DRV8835 itself was not re-run, but what reaches
  it is the same sequence of levels as before. Logic-analyser timing (the
  `set_multiple` question) is still open and optional. OutputGroup and
  StepperMotor are in the guide and README as of 2026-12-17.

## Release / tooling readiness

`0.1.0` is out. What follows is the state of everything around it.

- [x] **`0.1.0` published to RubyGems on 2026-09-29** (00:23 UTC), tagged
      `v0.1.0` at `db6d1ca`. Confirmed after the fact: `gem install rgpio` from
      RubyGems into a clean `GEM_HOME` works on the dev Pi 5 (libgpiod 2.2.1
      detected, every public class present), and the metadata URLs
      (`changelog_uri` / `source_code_uri` / `bug_tracker_uri`) all resolve. The
      push needed an OTP, since `rubygems_mfa_required` is set. No GitHub Release
      was created — the tag and the CHANGELOG carry the same information, and the
      Releases page can be filled in later if it is ever wanted.
- [x] GitHub Actions CI running the logic-only test suite (no hardware needed) —
      `.github/workflows/ci.yml`, Ruby 3.3 / 3.4 / 4.0, bundler-less (the committed
      lock is pinned to the aarch64 dev box). A `RuboCop` lint job runs alongside.
- [x] RuboCop lint configuration — `.rubocop.yml` tuned to the project's style;
      the tree is clean. `rake` runs test + rubocop.
- [x] Integration tests for `LineRequest` / edge events —
      `test/integration/loopback_test.rb`, run with
      `RGPIO_LOOPBACK=17:27 rake integration` (GPIO17 jumpered to GPIO27; every
      test skips without the variable, and `rake test` / CI do not load it).
      Passing on the dev Pi 5 (kernel 6.18). Finding: edges a few µs apart are
      lost or mistyped by the kernel with `edge: :both`; ≥ 0.1 ms apart was
      reliable.
- [ ] Optional: RuboCop extensions (`rubocop-minitest`, `rubocop-rake`).
- [x] `required_ruby_version` lowered to `>= 3.3` to match Trixie's default
      `ruby` (so `gem install rgpio` works on a stock Trixie box). Verified on
      Ruby 3.3.8; CI tests 3.3, 3.4 and 4.0, and the dev box runs 4.0.4.

## Environment caveats (not yet pinned as spec)

- **PWM overlay parameters vary by kernel version.** The `dtoverlay` `pin`/`func`
  values in the guide are correct for current Trixie kernels; if they change,
  the definitive list is in `/boot/firmware/overlays/README` on the Pi.
- **PWM sysfs chip number varies by kernel version.** On Pi 5 the RP1 header PWM
  is typically `pwmchip2`, but this is auto-detected rather than assumed. (On the
  current dev Pi 5 it is actually `pwmchip0`.)
- **Without the header PWM overlay, auto-detection can select the RP1 fan PWM.**
  When the header PWM0 (`1f00098000`) is not enabled via dtoverlay, the only PWM
  chip present may be the RP1 fan controller PWM1 (`1f0009c000`), which also
  reports `npwm == 4`. `detect_pwm_chip!` prefers the header address first, but
  falls back to `npwm == 4` and would then pick the fan chip. Enable the header
  PWM overlay before using `HardwarePWM(gpio:)`, or pass `chip:` explicitly.
