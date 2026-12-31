# IcePilot rev A — Pi ↔ FPGA SPI protocol

**Protocol version 2.2** (`VERSION` register = `0x0202`). Minimal feature set.

This file is the interface contract between the IcePilot gateware (this repository) and
the ArduPilot drivers (`libraries/AP_IcePilot`, used by the Linux and QNX HALs).
It is the single source of truth: if the gateware and this file disagree, the gateware is
wrong. Every change goes in the [changelog](#changelog) at the end.

Scope of 2.x: 16 PWM outputs at a fixed 50 Hz, PPM input decoded in the FPGA, safety
button, safety LED, RGB LED on/off, buzzer tone, and (2.1) a clock counter and clock
reference so the Pi can measure the FPGA clock. (2.2) The watchdog also drops `SERVO_OE`,
and while no commands arrive the safety LED breathes, the RGB LED is off and the buzzer silent. Nothing else (no DShot, OneShot, GPIO,
capture, FIFOs or interrupts).

---

## 1. Physical layer

| Item | Value |
|---|---|
| Bus | Pi **SPI6, CE0** (`/dev/io-spi/spi6/fpga`): GPIO18 CS, GPIO19 MISO, GPIO20 MOSI, GPIO21 SCLK |
| FPGA pins | SCK = 15, **MOSI = 14** (IOB_32a_SPI_SO), **MISO = 17** (IOB_33b_SPI_SI), CS = 18 |
| SPI mode | **Mode 0** (CPOL = 0, CPHA = 0), MSB first |
| Word size | 8-bit transfers; any number of bytes per transaction |
| **SCLK max** | **8 MHz** (recommended 4–8 MHz; BCM2711 CDIV 64 → 7.8125 MHz) |
| CS timing | ≥ 50 ns CS↓ → first SCLK↑; ≥ 50 ns last SCLK↓ → CS↑; ≥ 100 ns CS high between transactions |
| MISO | **Hi-Z whenever CS is high** (the net is shared with the config flash SO and the MCP2518FD) |
| `FPGA_IRQ` (GPIO25) | not an interrupt: clock reference, core clock / 2²³ (5.72 Hz at 48 MHz, 50 % duty), §8 |

The FPGA core runs at a nominal 48 MHz (§8) and oversamples SCLK/MOSI/CS. Each read register is fetched after
the bits that select it have been received. MISO is valid ≤ 95 ns after the SCLK edge
that completed the previous register, hence the 8 MHz limit.

## 2. Framing

- **Byte 0 = command:** bit 7 = **R/W (1 = read, 0 = write)**, bits 6..0 = **register address**.
- **All registers are 16 bits.** The address is a register (16-bit word) address.
- **Data bytes follow, little-endian:** low byte of register A, high byte of A, low byte of
  A+1, …. The address **auto-increments** after every register (wraps 0x7F → 0x00).
- **Writes are atomic:** a register updates when its high byte arrives. A trailing lone
  low byte is discarded.
- **Reads are atomic:** the 16-bit value is snapshotted when its low byte starts.
- In a read, MISO is `0x00` during the command byte; send `0x00` on MOSI after it.
- Unlisted addresses read `0x0000` and ignore writes. Writes to read-only registers are ignored.

```
Read ID           : 80 00 00 00 00                    → MISO: xx 49 43 45 50  ("ICEP")
Write CH1..CH16   : 10 v1L v1H v2L v2H ... v16L v16H   (33 bytes)
Read RCIN block   : A0 00 00 [00 00]*16                → RCIN_STATUS, RCIN_CH1..16
Write SCRATCH     : 03 EF BE                           (SCRATCH = 0xBEEF)
```

## 3. Register map

| Addr | Name | Access | Reset | Description |
|---|---|---|---|---|
| 0x00 | `ID_LO` | R | `0x4349` | bytes `'I' 'C'` |
| 0x01 | `ID_HI` | R | `0x5045` | bytes `'E' 'P'` → 0x00..0x01 read as ASCII `ICEP` |
| 0x02 | `VERSION` | R | `0x0200` | [15:8] major, [7:0] minor |
| 0x03 | `SCRATCH` | RW | `0x0000` | link test, no effect |
| 0x04 | `STATUS` | R | — | §3.1 |
| 0x05 | `CONTROL` | RW | `0x0000` | bit 0 `OUT_EN`: request `SERVO_OE` high (§4) |
| 0x06 | `LEDS` | RW | `0x0001` | bit 0 safety LED, bit 1 RGB red, bit 2 RGB green, bit 3 RGB blue (1 = on) |
| 0x07 | `BUZZER` | RW | `0x0000` | tone period in µs, 50 % duty. 0, or outside 50–10000, = silent |
| 0x08 | `CLK_CNT_LO` | R | — | core clock cycles counted, bits 15:0 (snapshot, §8) |
| 0x09 | `CLK_CNT_HI` | R | — | bits 31:16 of the same snapshot |
| 0x0F | `BUILD_ID` | R | build | 16 bits of a hash of the sources, constraints and clock option (Makefile) |
| 0x10–0x1F | `CH[n]` | RW | `0x0000` | PWM pulse width of channel n+1 in µs, 0 = no pulse. Writing kicks the watchdog |
| 0x20 | `RCIN_STATUS` | R | `0x0000` | [4:0] channels in the last good PPM frame (0 = none yet), [15:8] frame counter (+1 per good frame, wraps) |
| 0x21–0x30 | `RCIN_CH[n]` | R | `0x0000` | PPM channel n+1 in µs (last value received) |

### 3.1 STATUS (0x04)

| Bit | Name | Meaning |
|---|---|---|
| 0 | `SAFETY_SW` | debounced safety button, **1 = pressed** |
| 1 | `WDT_TRIPPED` | no `CH` write for 100 ms: all pulses stopped and `SERVO_OE` low (2.2) |
| 2 | `SERVO_OE` | actual `SERVO_OE` pin state |
| 3 | `VALUES_WRITTEN` | at least one `CH` write since configuration |
| 4 | `CLK_INTERNAL` | 1 = core clock from the internal oscillator (`SB_HFOSC`), 0 = 12 MHz oscillator + PLL (2.1) |

Bits 15..5 read 0. A driver can treat a STATUS value with any of them set as a failed
read (an unconfigured FPGA leaves MISO floating high).

## 4. Servo outputs

- **16 channels**, CH1–16 = FPGA pins 12, 11, 10, 9, 6, 4, 3, 2, 48, 47, 46, 45, 44, 43, 42, 38.
  The pins are outputs only.
- **Fixed 50 Hz** (20 000 µs frame). All 16 pulses start together at the frame start; each
  pulse lasts `CH[n]` µs (1 µs resolution). A value of 0 means the output stays low.
  Values ≥ 20000 give a constant high level, so keep them below that.
- A value written in the middle of a pulse changes that pulse's end, but never creates a
  second pulse in the same frame.
- **`SERVO_OE`** (pin 13, enables both TXS0108E translators) is high only when
  `CONTROL.OUT_EN` = 1 **and** a `CH` register has been written since configuration
  **and** the watchdog has not tripped (2.2).
  It is low after configuration, so the header pins are Hi-Z until the Pi has written
  values and enabled the outputs. Recommended order: write `CH1..16`, then `CONTROL = 1`.
- **Watchdog:** once a `CH` register has been written, if no `CH` write arrives for 100 ms
  (between 100 and 101 ms), all outputs go low (no pulses), `SERVO_OE` goes low so the
  header pins are Hi-Z (2.2; 2.0–2.1 left it as it was), and `STATUS.WDT_TRIPPED` = 1.
  The next `CH` write clears the trip: `SERVO_OE` returns at once (if `OUT_EN` = 1),
  with the outputs low until pulses resume at the next frame. Write all 16 `CH` registers every loop (one 33-byte burst).

## 5. RC input (PPM)

- RCIN (pin 21) is decoded as **PPM (PPM-sum)** in the FPGA. Either polarity works: the
  decoder times the interval between consecutive rising edges.
- An interval **≥ 2700 µs** is the sync gap. Each interval between 700 and 2300 µs is the
  next channel, stored in `RCIN_CH[n]` as soon as it is received (up to 16 channels). Any
  other interval marks the frame bad; the decoder then waits for the next sync gap.
- A good frame (4–16 channels) is published 2700 µs after its last rising edge, that is,
  as soon as the sync gap is recognised: `RCIN_STATUS` gets the channel count and its
  frame counter increments. A frame with more than 16 channels is bad.
- The driver should poll `RCIN_STATUS` (for example at 50–100 Hz). When the frame
  counter changes, it reads `RCIN_CH1..count`. When it hasn't changed for more than about
  100 ms, the RC signal is lost (ArduPilot RC failsafe). Values from a frame in progress
  may mix with the previous frame. That is harmless for RC, and it is how PPM behaves
  on ChibiOS as well.

## 6. Safety button, LEDs, buzzer

- **Button** (pin 36, active-high): synchronised, sampled every 1 ms, and it changes state
  only after 16 equal samples (16 ms debounce). Read it in `STATUS.SAFETY_SW`. The press
  logic (hold ≥ 1 s to toggle, `BRD_SAFETYOPTION`) is in the driver. The gateware does
  not gate the outputs on safety, so the driver writes 0 to the channels it must keep
  quiet while safety is on.
- **Safety LED** (pin 32): while `CH` writes arrive, `LEDS` bit 0 (reset value on). The
  driver makes the patterns (blink while safety on, solid when off) by writing `LEDS`.
  With no commands, that is before the first `CH` write or while the watchdog is tripped,
  the gateware fades the LED in and out by itself (2.2): brightness 0 → full → 0 in
  255 steps of 6 ms each way (~3 s cycle), duty = brightness², ~1 kHz PWM. It shows the
  gateware is configured and waiting, and that a running autopilot has stopped sending.
- **No commands** (2.2): before the first `CH` write and while the watchdog is tripped, the
  RGB LED is off and the buzzer silent, whatever `LEDS` and `BUZZER` hold, so a stopped
  autopilot leaves no stale status colour or tone. The registers keep their values (they
  read back as written) and apply again from the next `CH` write. Write a `CH` register
  first to light the RGB LED or sound the buzzer.
- **RGB LED** (pins 41/40/39 = red/green/blue): `LEDS` bits 1–3, on/off only. `SB_RGB_DRV`
  constant-current sinks at fixed currents: red 12 mA, green 8 mA, blue 4 mA (hardware
  doc §10 limits).
- **Buzzer** (pin 37): `BUZZER` = tone period in µs (frequency = 1e6 / period), 50 % duty
  square wave. Silent when 0 or outside 50–10000 µs (100 Hz – 20 kHz), so the output never
  stays high; it is high for at most 5 ms at a time. The magnetic buzzer is loudest near
  4 kHz (`BUZZER` = 250). ArduPilot `ToneAlarm`: write `1e6/freq` to play a note and 0
  for silence.

## 7. Driver checklist

1. Boot step (README.md, "Flashing"): CRESET pulse, wait for CDONE.
2. Read 0x00 with 4 data bytes: expect `ICEP`. Read `VERSION` and `BUILD_ID` and compare
   them with the bitstream the firmware carries (§9); reflash only if they differ.
3. Measure the core clock (§8) and scale every time value written or read.
4. Write `CH1..16` (burst at 0x10), then `CONTROL = 0x0001`.
5. Every loop: burst-write `CH1..16` (≤ 100 ms apart).
6. Poll `STATUS` (button) and the RCIN block (0x20..0x30).
7. Notify: write `LEDS` and `BUZZER` as needed.

## 8. Core clock and its measurement (2.1)

Rev A boards run the core from the iCE40's internal oscillator (`SB_HFOSC`, 48 MHz,
`CLKHF_DIV 0b00`): their 12 MHz oscillator was fitted backwards and is dead. The internal
oscillator is not precise: the rev A board measured 48.13–48.15 MHz at room temperature
(+0.3 %), and the datasheet tolerance over temperature is several percent. Every time in
this protocol is counted in core clocks (1 µs = 48 clocks), so it scales with the clock:
servo pulse widths and the 20 ms frame, PPM values, the buzzer period, the debounce and the
watchdog. Boards with a working oscillator can use the PLL build (`make pll`,
`STATUS.CLK_INTERNAL` = 0), which is crystal-accurate.

- **`CLK_CNT`** (0x08–0x09): a free-running 32-bit count of core clock cycles (wraps every
  ~89 s). It is copied into a snapshot when CS falls, and both registers read that
  snapshot, so read them in one transaction (`88 00 00 00 00`) to get one 32-bit value.
- **Measuring:** read `CLK_CNT` twice, a known time apart on the Pi's clock (≥ 1 s), and
  timestamp each read at the start of the transfer (or the middle of a short one).
  f = ΔCLK_CNT / Δt. With ~50 µs of scheduling jitter, 1 s gives ~50 ppm and 10 s ~5 ppm.
  Repeat now and then: the oscillator drifts with temperature.
- **Scaling:** let k = f / 48 MHz. One FPGA "µs" lasts 1/k µs. To get a pulse of T µs,
  write `round(T × k)`; a PPM value v is `v / k` µs; a buzzer tone of F Hz is
  `round(k × 1e6 / F)`. The 50 Hz frame and the 100 ms watchdog scale by 1/k (by
  0.3 % on rev A), which is harmless.
- **`FPGA_IRQ`** (GPIO25) carries bit 22 of the same counter: a square wave at
  f / 2²³ (5.72 Hz at 48 MHz). It is a reference to check the clock with a scope or a
  GPIO timestamp; the SPI counter is the precise way.

## 9. Version check and reflash

`VERSION` and `BUILD_ID` identify the bitstream. The build writes them next to the
bitstream, in `build/icepilot.id` (`"0201 7049"`: VERSION, BUILD_ID in hex). The firmware
embeds both files; at start-up it reads the FPGA's ID, `VERSION` and `BUILD_ID` and reflashes
the configuration flash only if the FPGA does not answer `ICEP` or either value differs.
After configuring, the iCE40 leaves the flash in deep power-down: send RES (`0xAB`) and wait
≥ 35 µs before any other flash command, or reads return `FF` and erases time out. The
reflash sequence is in README.md, "Flashing".

---

## Changelog

| Date | Version | Change |
|---|---|---|
| 2026-11-22 | 1.0 | First version (full IOMCU-like feature set). Not implemented. |
| 2026-11-22 | 2.0 | **Replaces 1.0.** Simplified to the minimum: fixed 50 Hz PWM on 16 channels, PPM decoded in the FPGA, button/LEDs/buzzer. New register map. MOSI = FPGA pin 14, MISO = pin 17 (corrected from the schematic). |
| 2026-12-09 | 2.2 | The watchdog also drops `SERVO_OE` (header pins Hi-Z) until the next `CH` write. While no commands arrive (before the first `CH` write and while the watchdog is tripped) the safety LED breathes (fades in and out, ~3 s), the RGB LED is off and the buzzer silent; `LEDS` and `BUZZER` apply otherwise. Registers unchanged. |
| 2026-12-08 | 2.1 | Core clock from the internal oscillator by default (rev A's 12 MHz oscillator is dead); PLL build kept as an option. New `CLK_CNT_LO/HI` (0x08–0x09), `STATUS.CLK_INTERNAL` (bit 4), `FPGA_IRQ` = clock / 2²³ reference. `BUILD_ID` is a hash of the sources. §8 clock measurement, §9 version check. A 2.0 driver that rejects STATUS values with reserved bits set must accept bit 4. |
