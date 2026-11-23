# IcePilot rev A — Pi ↔ FPGA SPI protocol

**Protocol version 2.0** (`VERSION` register = `0x0200`). Minimal feature set.

This file is the interface contract between the IcePilot gateware (this repository) and
the ArduPilot QNX HAL drivers (`AP_HAL_QNX` RCOutput / RCInput / safety / notify).
It is the single source of truth: if the gateware and this file disagree, the gateware is
wrong. Every change goes in the [changelog](#changelog) at the end.

Scope of 2.0: 16 PWM outputs at a fixed 50 Hz, PPM input decoded in the FPGA, safety
button, safety LED, RGB LED on/off, buzzer tone. Nothing else (no DShot, OneShot, GPIO,
capture, FIFOs or IRQ).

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
| `FPGA_IRQ` (GPIO25) | not used in 2.0, driven low |

The FPGA runs at 48 MHz and oversamples SCLK/MOSI/CS. Each read register is fetched after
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
| 0x0F | `BUILD_ID` | R | build | low 16 bits of the gateware git hash |
| 0x10–0x1F | `CH[n]` | RW | `0x0000` | PWM pulse width of channel n+1 in µs, 0 = no pulse. Writing kicks the watchdog |
| 0x20 | `RCIN_STATUS` | R | `0x0000` | [4:0] channels in the last good PPM frame (0 = none yet), [15:8] frame counter (+1 per good frame, wraps) |
| 0x21–0x30 | `RCIN_CH[n]` | R | `0x0000` | PPM channel n+1 in µs (last value received) |

### 3.1 STATUS (0x04)

| Bit | Name | Meaning |
|---|---|---|
| 0 | `SAFETY_SW` | debounced safety button, **1 = pressed** |
| 1 | `WDT_TRIPPED` | no `CH` write for 100 ms: all pulses stopped |
| 2 | `SERVO_OE` | actual `SERVO_OE` pin state |
| 3 | `VALUES_WRITTEN` | at least one `CH` write since configuration |

## 4. Servo outputs

- **16 channels**, CH1–16 = FPGA pins 12, 11, 10, 9, 6, 4, 3, 2, 48, 47, 46, 45, 44, 43, 42, 38.
  The pins are outputs only.
- **Fixed 50 Hz** (20 000 µs frame). All 16 pulses start together at the frame start; each
  pulse lasts `CH[n]` µs (1 µs resolution). A value of 0 means the output stays low.
  Values ≥ 20000 give a constant high level, so keep them below that.
- A value written in the middle of a pulse changes that pulse's end, but never creates a
  second pulse in the same frame.
- **`SERVO_OE`** (pin 13, enables both TXS0108E translators) is high only when
  `CONTROL.OUT_EN` = 1 **and** a `CH` register has been written since configuration.
  It is low after configuration, so the header pins are Hi-Z until the Pi has written
  values and enabled the outputs. Recommended order: write `CH1..16`, then `CONTROL = 1`.
- **Watchdog:** once a `CH` register has been written, if no `CH` write arrives for 100 ms
  (between 100 and 101 ms), all outputs go low (no pulses), and `STATUS.WDT_TRIPPED` = 1.
  `SERVO_OE` stays as it is. The next `CH` write clears the trip, and pulses resume at
  the next frame. Write all 16 `CH` registers every loop (one 33-byte burst).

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
- **Safety LED** (pin 32): `LEDS` bit 0. The reset value is on, which shows the gateware is
  configured before ArduPilot starts. The driver makes the patterns (blink while safety
  on, solid when off) by writing `LEDS`.
- **RGB LED** (pins 41/40/39 = red/green/blue): `LEDS` bits 1–3, on/off only. `SB_RGB_DRV`
  constant-current sinks at fixed currents: red 12 mA, green 8 mA, blue 4 mA (hardware
  doc §10 limits).
- **Buzzer** (pin 37): `BUZZER` = tone period in µs (frequency = 1e6 / period), 50 % duty
  square wave. Silent when 0 or outside 50–10000 µs (100 Hz – 20 kHz), so the output never
  stays high; it is high for at most 5 ms at a time. The magnetic buzzer is loudest near
  4 kHz (`BUZZER` = 250). ArduPilot `ToneAlarm`: write `1e6/freq` to play a note and 0
  for silence.

## 7. Driver checklist

1. Boot step (hardware doc §5): CRESET pulse, wait for CDONE.
2. Read 0x00 with 4 data bytes: expect `ICEP`. Read `VERSION`; major must be 2.
3. Write `CH1..16` (burst at 0x10), then `CONTROL = 0x0001`.
4. Every loop: burst-write `CH1..16` (≤ 100 ms apart).
5. Poll `STATUS` (button) and the RCIN block (0x20..0x30).
6. Notify: write `LEDS` and `BUZZER` as needed.

---

## Changelog

| Date | Version | Change |
|---|---|---|
| 2026-11-22 | 1.0 | First version (full IOMCU-like feature set). Not implemented. |
| 2026-11-22 | 2.0 | **Replaces 1.0.** Simplified to the minimum: fixed 50 Hz PWM on 16 channels, PPM decoded in the FPGA, button/LEDs/buzzer. New register map. MOSI = FPGA pin 14, MISO = pin 17 (corrected from the schematic). |
