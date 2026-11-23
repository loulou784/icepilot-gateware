# IcePilot rev A — Pi ↔ FPGA SPI protocol

**Protocol version 1.0** (`VERSION` register = `0x0100`).

This file is the interface contract between the IcePilot gateware (this repository) and
the ArduPilot QNX HAL drivers (`AP_HAL_QNX` RCOutput / RCInput / GPIO / safety / notify).
It is the single source of truth: if the gateware and this file disagree, the gateware is
wrong. Every change goes in the [changelog](#changelog) at the end.

Hardware references are to `icepilot-rev-a-hardware.md` (§ numbers).

---

## 1. Physical layer

| Item | Value |
|---|---|
| Bus | Pi **SPI6, CE0** (`/dev/io-spi/spi6/fpga`), GPIO18 CS, GPIO19 MISO, GPIO20 MOSI, GPIO21 SCLK |
| SPI mode | **Mode 0** (CPOL = 0, CPHA = 0). MOSI sampled on SCLK rising, MISO changes after SCLK rising |
| Bit order | MSB first |
| Word size | 8-bit transfers. Any multiple of 8 bits per transaction (32-bit QNX transfers are fine, they are just 4 bytes) |
| **SCLK max** | **8 MHz.** Recommended 4–8 MHz. (BCM2711 SPI6 at core 500 MHz: CDIV 64 → 7.8125 MHz.) |
| CS setup | ≥ 50 ns from CS falling to the first SCLK rising edge |
| CS hold | ≥ 50 ns from the last SCLK falling edge to CS rising |
| CS high time | ≥ 100 ns between transactions |
| MISO | **Hi-Z whenever CS is high** (combinational from the CS pin; the bus is shared with the MCP2518FD on CE1) |
| IRQ | `FPGA_IRQ` → Pi **GPIO25**, active-high level, 4.7k board pull-down (§3 of this file) |

The FPGA core runs at 48 MHz and oversamples SCLK/MOSI/CS (2-flop synchroniser). The 8 MHz
limit comes from the MISO path: the first data byte of a read is fetched after the last
address bit has been sampled, and must be on MISO within one SCLK period (worst case ≈ 95 ns
after the SCLK rising edge). It is verified in simulation at 8 MHz with the SCLK phase
swept against the 48 MHz clock.

## 2. Framing

```
CS  ‾‾\_______________________________________________________/‾‾
MOSI    [ R/W | A6..A0 ][ D0 ][ D1 ][ D2 ][ D3 ] ...
             command      low   high  low   high
                          byte  byte  byte  byte
                         |-- reg A --|-- reg A+1 --| ...
```

- **Byte 0 = command:** bit 7 = **R/W (1 = read, 0 = write)**, bits 6..0 = **register address** (0x00–0x7F).
- **All registers are 16 bits.** The address is a *register* (16-bit word) address, not a byte address.
- **Data bytes follow, little-endian:** low byte of register A, high byte of register A, low byte of A+1, high byte of A+1, …
- **Auto-increment:** after each complete register (2 bytes) the address increments by one, wrapping 0x7F → 0x00, **except** at the FIFO data registers, which do not advance (see table below). This lets you read a count and then drain a FIFO in a single burst.
- **Writes are atomic per register:** the low byte is held in a shadow; the register is updated when its high byte arrives. If CS rises after a low byte only, that half-register is **discarded** and `IRQ_STATUS.SPI_ERR` is set.
- **Reads are atomic per register:** the whole 16-bit value is snapshotted when its low byte starts shifting out.
- **32-bit values** (`TIME_US`, capture FIFO entries) are register pairs. Reading the low register snapshots the high one; read low first, then high (in the same or a later transaction).
- In a **write**, MISO carries no meaning. In a **read**, MISO during the command byte is `0x00`; MOSI after the command byte is ignored (send `0x00`).
- **Reserved addresses** read `0x0000` and ignore writes. Writes to read-only registers are ignored, except where a side effect is listed.
- There is no CRC. Read `ID_LO`/`ID_HI` at start-up, and use `SCRATCH` to test the link.

Auto-increment exceptions:

| After reading/writing | Next register |
|---|---|
| `0x42` CAP_HI | `0x41` CAP_LO (so the burst stays in the capture FIFO window) |
| `0x64` RCIN_DATA | `0x64` RCIN_DATA (stays) |

Examples (hex bytes on MOSI):

```
Read ID (4 data bytes)         : 80 00 00 00 00        → MISO: xx 49 43 45 50   ("ICEP")
Write SCRATCH = 0xBEEF          : 03 EF BE
Write CH_VALUE1..16 in one go   : 20 v1L v1H v2L v2H ... v16L v16H   (33 bytes)
Read RCIN count + up to 32 items: E3 00 00 [00 00]*32   → count, then entries
```

## 3. Register map

R = read-only, RW = read/write (reads back what was written), W = write-only (reads 0).
"Reset" is the value after configuration (CRESET → CDONE).

| Addr | Name | Access | Reset | Description |
|---|---|---|---|---|
| 0x00 | `ID_LO` | R | `0x4349` | bytes `'I' 'C'` |
| 0x01 | `ID_HI` | R | `0x5045` | bytes `'E' 'P'` → reading 0x00..0x01 gives ASCII `ICEP` |
| 0x02 | `VERSION` | R | `0x0100` | protocol version: [15:8] major, [7:0] minor. Major changes are incompatible |
| 0x03 | `SCRATCH` | RW | `0x0000` | link test; no effect |
| 0x04 | `STATUS` | R | — | §3.1 |
| 0x05 | `CONTROL` | RW | `0x0004` | §3.2 |
| 0x06 | `IRQ_EN` | RW | `0x0000` | 1 = that `IRQ_STATUS` bit drives `FPGA_IRQ` |
| 0x07 | `IRQ_STATUS` | R/W1C | `0x0001` | §4. Write 1 to clear a bit |
| 0x08 | `WDT_TIMEOUT` | RW | `100` | watchdog timeout in ms (1–65535; 0 behaves as 1). §5 |
| 0x09 | `SAFETY_MASK` | RW | `0x0000` | bit n = 1: channel n+1 keeps running while safety is on (`BRD_SAFETY_MASK`). §6 |
| 0x0A | `PERIOD_A` | RW | `20000` | frame period of bank A (CH1–8) in µs. Values < 100 act as 100. §7.2 |
| 0x0B | `PERIOD_B` | RW | `20000` | frame period of bank B (CH9–16) in µs |
| 0x0C | `TRIGGER` | W | — | bit 0 = start a frame on bank A now, bit 1 = bank B. §7.2 |
| 0x0D | `GPIO_OUT` | RW | `0x0000` | bit n drives channel n+1 when its mode is `GPIO_OUT` |
| 0x0E | `GPIO_IN` | R | — | bit n = current level of channel n+1's pin (any mode; synchronised, ~40 ns latency) |
| 0x0F | `BUILD_ID` | R | build | gateware build identifier (low 16 bits of the git hash, `0x0000` if unknown) |
| 0x10–0x1F | `CH_MODE[n]` | RW | `0x0000` | mode of channel n+1. §7.1 |
| 0x20–0x2F | `CH_VALUE[n]` | RW | `0x0000` | output value of channel n+1 (µs or DShot value). Writing kicks the watchdog. §7 |
| 0x30–0x3F | `CH_FAILSAFE[n]` | RW | `0x0000` | value used instead of `CH_VALUE` while the watchdog is tripped |
| 0x40 | `CAP_COUNT` | R (W: flush) | `0` | entries in the capture FIFO (0–512). Writing any value flushes the FIFO and clears `STATUS.CAP_OVF`. §8 |
| 0x41 | `CAP_LO` | R | — | capture FIFO head, low register (snapshots `CAP_HI`) |
| 0x42 | `CAP_HI` | R | — | capture FIFO head, high register; **reading it pops the entry**. Auto-increment goes back to 0x41 |
| 0x43–0x5F | — | — | — | reserved |
| 0x60 | `RCIN_CTRL` | RW | `0x0000` | §9. **Every write flushes the RCIN FIFO and resets the receiver** |
| 0x61 | `RCIN_BAUD_DIV` | RW | `480` | UART bit time in 48 MHz clocks (= 48 000 000 / baud). Values < 16 act as 16 |
| 0x62 | `RCIN_THRESH` | RW | `1` | `IRQ_STATUS.RCIN` is set while `RCIN_COUNT` ≥ this (0 acts as 1) |
| 0x63 | `RCIN_COUNT` | R | `0` | entries in the RCIN FIFO (0–1024) |
| 0x64 | `RCIN_DATA` | R | — | RCIN FIFO head; **reading it pops**; does not auto-increment |
| 0x65–0x6F | — | — | — | reserved |
| 0x70 | `TIME_US_LO` | R | — | free-running µs counter [15:0] (snapshots `TIME_US_HI`) |
| 0x71 | `TIME_US_HI` | R | — | µs counter [31:16], as snapshotted by the last `TIME_US_LO` read |
| 0x72–0x77 | — | — | — | reserved |
| 0x78 | `SAFETY_LED` | RW | `0x5555` | safety LED pattern, 1 bit per 100 ms, bit 0 first, repeats every 1.6 s. §6 |
| 0x79 | `BUZZER_PERIOD` | RW | `0` | buzzer period in µs; 0 or outside 50–10000 = silent. §10 |
| 0x7A | `BUZZER_HIGH` | RW | `0` | buzzer high time in µs; clamped to `BUZZER_PERIOD/2` |
| 0x7B | `RGB_R` | RW | `0` | red duty, [7:0] 0 = off … 255 = full |
| 0x7C | `RGB_G` | RW | `0` | green duty |
| 0x7D | `RGB_B` | RW | `0` | blue duty |
| 0x7E–0x7F | — | — | — | reserved |

### 3.1 STATUS (0x04, read-only)

| Bit | Name | Meaning |
|---|---|---|
| 0 | `PLL_LOCK` | 48 MHz PLL locked (the core is held in reset otherwise, so this reads 1) |
| 1 | `SAFETY_SW` | debounced safety button, **1 = pressed** |
| 2 | `WDT_TRIPPED` | watchdog tripped: failsafe values are being output |
| 3 | `SERVO_OE` | actual state of the `SERVO_OE` pin (1 = translators enabled) |
| 4 | `RCIN_LEVEL` | current RCIN line level after the optional inversion |
| 5 | `RCIN_OVF` | RCIN FIFO overflowed (entries lost); cleared by writing `RCIN_CTRL` |
| 6 | `CAP_OVF` | capture FIFO overflowed or an edge was missed; cleared by writing `CAP_COUNT` |
| 7 | `VALUES_WRITTEN` | at least one `CH_VALUE` write since reset (watchdog armed, `SERVO_OE` allowed) |
| 15:8 | — | 0 |

### 3.2 CONTROL (0x05, RW, reset `0x0004`)

| Bit | Name | Reset | Meaning |
|---|---|---|---|
| 0 | `OUT_EN` | 0 | request `SERVO_OE` high (see §5) |
| 1 | `SAFETY_OFF` | 0 | 1 = safety off (outputs live). 0 = safety on: masked as in §6 |
| 2 | `WDT_EN` | 1 | watchdog enabled |
| 3 | `WDT_OE_OFF` | 0 | on watchdog trip, also drop `SERVO_OE` (all channels Hi-Z) instead of only switching to failsafe values |
| 15:4 | — | 0 | reserved, write 0 |

## 4. Interrupts (`FPGA_IRQ`, Pi GPIO25)

`FPGA_IRQ = OR(IRQ_STATUS & IRQ_EN)`, active-high **level**. It stays high until the Pi
clears the enabled pending bits (write 1s to `IRQ_STATUS`) or disables them. Use a rising-edge
or high-level interrupt on GPIO25. The board pull-down holds it low while the FPGA is
unconfigured.

Every bit is sticky and set by hardware; write 1 to clear. "Level" bits are set again
on the next clock if their condition still holds, so clearing them only works once the
cause is gone (for example the FIFO has been drained).

| Bit | Name | Set when |
|---|---|---|
| 0 | `RESET` | the core came out of reset (configuration or PLL relock). Reset value 1. Use it to detect an FPGA reload: re-initialise all registers |
| 1 | `WDT` | the watchdog tripped (edge) |
| 2 | `SAFETY` | the debounced safety button changed state (press or release) |
| 3 | `RCIN` | level: `RCIN_COUNT ≥ RCIN_THRESH` |
| 4 | `RCIN_OVF` | an RCIN entry was dropped because the FIFO was full |
| 5 | `CAP` | level: capture FIFO not empty |
| 6 | `CAP_OVF` | a capture entry was dropped |
| 7 | `GPIO` | a channel in `GPIO_IN` mode changed level |
| 8 | `SPI_ERR` | a transaction ended with half a register (odd number of data bytes) |
| 15:9 | — | 0 |

## 5. SERVO_OE, watchdog and failsafe

**`SERVO_OE`** (pin 13, enables both TXS0108E) is driven high only when all of these hold:

1. `CONTROL.OUT_EN` = 1;
2. at least one `CH_VALUE` register has been written since reset (`STATUS.VALUES_WRITTEN`);
3. not (watchdog tripped and `CONTROL.WDT_OE_OFF` = 1).

After configuration it is low, so all 16 channels are Hi-Z. The board also pulls it down
while the FPGA is unconfigured. Note that the TXS0108E is Hi-Z on **both** sides when OE is
low, so `GPIO_IN` and `CAPTURE` channels need `SERVO_OE` high too.

**Recommended init order:** write `CH_FAILSAFE[*]`, `PERIOD_A/B`, `CH_MODE[*]`, then
`CH_VALUE[*]`, then set `CONTROL.OUT_EN` (and `SAFETY_OFF` when ArduPilot's safety logic
allows it).

**Watchdog:**
- It is armed by the first `CH_VALUE` write after reset and enabled by `CONTROL.WDT_EN` (reset 1).
- It is **kicked by every completed write to any `CH_VALUE` register**. No other write
  kicks it (so a notify or LED thread cannot keep a dead output loop alive).
- If no kick arrives for `WDT_TIMEOUT` ms (default 100 ms, resolution 1 ms, so it trips
  after between `WDT_TIMEOUT` and `WDT_TIMEOUT+1` ms), it **trips**: `STATUS.WDT_TRIPPED`
  = 1, `IRQ_STATUS.WDT` is set, and every PWM/OneShot/DShot channel outputs its
  `CH_FAILSAFE` value instead of `CH_VALUE` from the next frame. With
  `CONTROL.WDT_OE_OFF` = 1, `SERVO_OE` drops too.
- The **next `CH_VALUE` write clears the trip**. Normal values resume from the next frame.
- `GPIO_OUT` channels are not affected by the watchdog or by safety.
- A failsafe value of 0 means "no pulses" for PWM/OneShot125 and "DShot 0 (stop)" for
  DShot. This matches the Cube IOMCU behaviour, where the FMU loads the failsafe PWM
  values in advance.

## 6. Safety switch and LED

- **Button:** `SAFETY_SW` (pin 36, on-board button and GPS1 pin 6), active-high. It is
  synchronised, sampled every 1 ms and debounced: it must be stable for 16 consecutive
  samples (16 ms) to change state. The state is in `STATUS.SAFETY_SW`. Each change sets
  `IRQ_STATUS.SAFETY`.
- **Policy is ArduPilot's, enforcement is the FPGA's:** the gateware does not toggle safety
  by itself. The QNX driver implements the same logic as ChibiOS `RCOutput::safety_update()`:
  the button held for ≥ 1 s toggles safety, subject to `BRD_SAFETYOPTION` and the arming
  state. It then writes `CONTROL.SAFETY_OFF`. `BRD_SAFETY_DEFLT=0` simply means the driver
  sets `SAFETY_OFF` = 1 at init.
- **Hardware gating** (like the IOMCU): while `CONTROL.SAFETY_OFF` = 0, every channel in
  PWM/OneShot125 mode whose bit in `SAFETY_MASK` is 0 outputs **no pulses** (held low),
  and every unmasked DShot channel sends **DShot value 0**. Safety is applied after the
  failsafe selection: safety on always wins.
- **LED:** `SAFETY_LED` (pin 32, on-board LED and GPS1 pin 7) shows `SAFETY_LED`
  register bit *k* during the *k*-th 100 ms slot of a 1.6 s cycle (bit 0 first). The reset
  value `0x5555` blinks at 5 Hz, which shows that the gateware is alive before ArduPilot
  starts. Suggested driver patterns, matching ChibiOS/IOMCU: safety on (disarmed)
  `0x5555`, safety off `0xFFFF`.

## 7. Channels

Channel *n* (1–16) is register index *n−1*. CH1–8 = **bank A**, CH9–16 = **bank B** (the two
TXS0108E, which are also the two voltage-jumper groups).

### 7.1 CH_MODE (0x10–0x1F)

| Bits | Field | Values |
|---|---|---|
| 3:0 | `MODE` | see below |
| 5:4 | `EDGE` (CAPTURE only) | 0 = both, 1 = rising, 2 = falling, 3 = both |
| 15:6 | — | reserved, write 0 |

| MODE | Name | Pin | `CH_VALUE` meaning |
|---|---|---|---|
| 0 | `OFF` (reset) | Hi-Z | — |
| 1 | `PWM` | driven | pulse width in µs (resolution 1 µs). 0 = no pulse |
| 2 | `ONESHOT125` | driven | value in µs as for PWM (1000–2000). The pulse is **value/8** µs (125–250 µs) with 125 ns resolution |
| 3 | `DSHOT150` | driven | DShot value, §7.3 |
| 4 | `DSHOT300` | driven | DShot value |
| 5 | `DSHOT600` | driven | DShot value |
| 6 | `GPIO_OUT` | driven | — (level from `GPIO_OUT` bit n) |
| 7 | `GPIO_IN` | Hi-Z | — (read `GPIO_IN`; changes set `IRQ_STATUS.GPIO`) |
| 8 | `CAPTURE` | Hi-Z | — (edges go to the capture FIFO, §8) |
| 9–15 | reserved | Hi-Z | behaves as `OFF` |

Mode changes take effect immediately: a pulse or DShot frame in progress may be cut short.
Change modes with `SERVO_OE` low, or accept one glitched frame. "OneShot" (ArduPilot
`MOT_PWM_TYPE=1`, 1000–2000 µs pulses at loop rate) is `PWM` mode used with `TRIGGER`.
DShot1200 and bidirectional DShot are not supported in protocol 1.0.

### 7.2 Frames, period and trigger

Each bank has a frame timer with 125 ns resolution. A **frame start** happens when:

- the timer reaches `PERIOD_x` µs (free-running PWM rate: 20000 = 50 Hz, 2500 = 400 Hz, …); or
- the Pi writes `TRIGGER` with the bank's bit set (OneShot/DShot synchronised to the main loop).

At a frame start, every PWM/OneShot125 channel in the bank with a non-zero effective value goes
high and every DShot channel starts a frame, all simultaneously. The timer restarts from 0, so
after a trigger the next free-running frame is `PERIOD_x` later. With a fast loop that triggers
every cycle, set `PERIOD_x` to the longest acceptable gap (for example 5000 µs for DShot) so
the ESCs keep receiving frames if the loop is late.

**A frame never cuts a pulse short:** a frame start, whether from the period or from a
trigger, waits until every pulse/frame in the bank has finished (DShot also keeps ≥ 2 bit
times of idle low). If the values are longer than the period, the period stretches. A
trigger that arrives while the bank is busy is remembered and fires as soon as the bank
goes idle.

**Pulse ends** when the bank timer reaches the *effective* value. The value is compared live, so
a `CH_VALUE` written in the middle of a pulse changes that pulse's width, but it can never
cause a second rising edge in the same frame.

**Effective value**, evaluated per channel:

```
v = WDT_TRIPPED ? CH_FAILSAFE[n] : CH_VALUE[n]
if (!CONTROL.SAFETY_OFF && !SAFETY_MASK[n]) v = 0
```

ArduPilot mapping: `set_freq(mask, hz)` → `PERIOD_x = 1e6 / hz` for the bank(s) in the
mask. As on STM32 timer groups, all channels in a bank share one rate. `cork()/push()`
→ write all `CH_VALUE` in one burst, then `TRIGGER` if the bank is in OneShot/DShot use.

### 7.3 DShot

- `CH_VALUE` [10:0] = DShot value (0 = stop/disarmed, 1–47 commands, 48–2047 throttle),
  [11] = telemetry request bit, [15:12] = 0.
- The gateware appends the 4-bit CRC: `crc = (x ^ (x >> 4) ^ (x >> 8)) & 0xF` with
  `x = CH_VALUE[11:0]`, and sends the 16-bit frame `{x, crc}` MSB first.
- Bit timing, from the 48 MHz clock (exact):

| Mode | Bit time | `1` high | `0` high | Frame (16 bits) |
|---|---|---|---|---|
| DSHOT150 | 6.667 µs (320 clk) | 5.000 µs (240) | 2.500 µs (120) | 106.7 µs |
| DSHOT300 | 3.333 µs (160 clk) | 2.500 µs (120) | 1.250 µs (60) | 53.3 µs |
| DSHOT600 | 1.667 µs (80 clk) | 1.250 µs (60) | 0.625 µs (30) | 26.7 µs |

- The line idles low. DShot commands that must be repeated (for example 6× for "save
  settings") are repeated by the driver, one frame per trigger.
- Hardware note: the TXS0108E edge rate may limit DShot600; fall back to DShot300 if a
  scope shows marginal edges (§7 of the hardware doc).

### 7.4 GPIO

`GPIO_OUT` (0x0D) drives channels in `GPIO_OUT` mode. `GPIO_IN` (0x0E) always shows all 16
pin levels. ArduPilot GPIO numbers 50–65 = channels 1–16 (Cube AUX numbering). `GPIO_OUT` is
not affected by safety or the watchdog (relays, camera triggers).

## 8. Input capture FIFO

Channels in `CAPTURE` mode record their selected edges (`CH_MODE.EDGE`) in a shared
**512-entry FIFO** with 1 µs timestamps from `TIME_US`. This lets the driver implement
`attach_interrupt()` callbacks with exact edge times: RPM, wheel encoders, PWM input. The
latency from the pin to the timestamp is under 1 µs.

Each entry is two registers:

| Register | Bits | Field |
|---|---|---|
| `CAP_LO` (0x41) | 15:0 | timestamp [15:0] (µs) |
| `CAP_HI` (0x42) | 15 | **VALID** (1 = real entry; 0 = FIFO was empty, entry = `0x0000 0x0000`) |
| | 14 | level after the edge (1 = rising edge, 0 = falling) |
| | 13:10 | channel index (0 = CH1 … 15 = CH16) |
| | 9:0 | timestamp [25:16] |

The timestamp is `TIME_US` mod 2^26 (wraps every 67.1 s). Extend it with `TIME_US`.
Reading `CAP_LO` snapshots the head entry; reading `CAP_HI` returns the snapshotted high half
and pops the entry, if it was valid. To drain the FIFO in one burst, read from 0x40:
`CAP_COUNT`, then `CAP_LO, CAP_HI` pairs, repeating. The address goes 0x42 → 0x41. Entries
read past the end have VALID = 0 and pop nothing.

If a channel gets a second selected edge before its first one has been queued (two edges
within about 0.3 µs), or the FIFO is full, the edge is lost and `STATUS.CAP_OVF` /
`IRQ_STATUS.CAP_OVF` are set.

## 9. RC input (RCIN, pin 21)

The gateware does not decode RC protocols. Like the Cube IOMCU feeding `AP_RCProtocol`,
it forwards raw data, and the driver calls `AP_RCProtocol::process_pulse()` or
`process_byte()`. The **1024-entry FIFO** is read through `RCIN_COUNT` and `RCIN_DATA`.

### 9.1 RCIN_CTRL (0x60, RW, reset 0)

| Bits | Field | Meaning |
|---|---|---|
| 1:0 | `MODE` | 0 = off, 1 = **pulse** (edge timing), 2 = **UART** (bytes), 3 = reserved (off) |
| 2 | `INVERT` | invert the line before decoding (**1 for SBUS**) |
| 3 | `PARITY_EN` | UART: a parity bit follows the 8 data bits |
| 4 | `PARITY_ODD` | UART: 1 = odd parity, 0 = even |
| 15:5 | — | reserved, write 0 |

**Every write to `RCIN_CTRL` flushes the FIFO, clears `RCIN_OVF` and resets the receiver.**
Write `RCIN_BAUD_DIV` before `RCIN_CTRL`.

### 9.2 Settings per protocol

| Protocol | `RCIN_CTRL` | `RCIN_BAUD_DIV` | Notes |
|---|---|---|---|
| PPM, SBUS-as-pulses, DSM/others via soft-serial | `0x0001` (pulse) | — | `process_pulse()` |
| PPM (inverted receivers) | `0x0005` | — | |
| **SBUS** (100 000 baud 8E2, inverted) | `0x000E` (UART, invert, even parity) | `480` | `process_byte(b, 100000)` |
| **CRSF / ELRS** RX-only (420 000 baud 8N1) | `0x0002` | `114` (−0.25 %) | `process_byte(b, 420000)` |
| CRSF at 416 666 baud | `0x0002` | `115` | |
| DSM / Spektrum (115 200 8N1) | `0x0002` | `417` (+0.08 %) | |
| FPort / inverted 115 200 | `0x0006` | `417` | |

Protocol auto-detection, as ArduPilot does it: the driver cycles through these settings
(for example every 500 ms with no valid frame), as ChibiOS does with its UART RCIN.
The UART receiver checks one stop bit, so 8E2 and 8E1 are received the same way.

### 9.3 FIFO entry format (`RCIN_DATA`, 16 bits)

Bit 15 = **VALID** in both modes. Reading `RCIN_DATA` with an empty FIFO returns `0x0000`
and pops nothing, so a burst read of `RCIN_COUNT` followed by N reads of `RCIN_DATA` is
safe for any N.

**Pulse mode:**

| Bits | Field |
|---|---|
| 15 | VALID = 1 |
| 14 | level of the pulse that just ended (1 = high pulse, 0 = low pulse) |
| 13:0 | pulse width in µs, saturating at 16383 |

An entry is pushed at every edge (after `INVERT`), describing the pulse that edge ended.
A level that lasts 16383 µs is reported once, as soon as it reaches 16383 µs (width
`0x3FFF`), and its eventual end produces no second entry. So an idle line produces at most
one entry. Feed consecutive (high, low) pairs to `process_pulse(width_high, width_low)`.

**UART mode:**

| Bits | Field |
|---|---|
| 15 | VALID = 1 |
| 14 | framing error (stop bit was 0) |
| 13 | parity error (only if `PARITY_EN`) |
| 12:8 | **idle gap before this byte**, in units of 128 µs, saturating at 31 (≥ 3.97 ms) |
| 7:0 | data byte |

The gap is measured from the previous byte's stop bit to this byte's start bit. The first
byte after enabling reports 31. It lets the driver rebuild per-byte timestamps
(`t[i] = t[i-1] + byte_time + gap*128 µs`) so the frame-gap detection in `AP_RCProtocol`
(SBUS, CRSF, …) keeps working when bytes are read in batches.

Bytes with a framing or parity error are still queued, with the error flag set. Drop them,
or count them for protocol detection.

## 10. Buzzer (pin 37)

- `BUZZER_PERIOD` in µs (tone frequency = 1e6 / period) and `BUZZER_HIGH` in µs (volume).
  The output is high for `min(BUZZER_HIGH, BUZZER_PERIOD/2)` µs at the start of every period.
- **The output can never stay high:** the period must be between 50 and 10000 µs
  (100 Hz–20 kHz), otherwise the buzzer is silent, and the high time is at most half
  the period, so at most 5 ms. Silence = write `BUZZER_PERIOD` = 0 (or `BUZZER_HIGH` = 0).
- The 5 V magnetic buzzer resonates near 4 kHz (`BUZZER_PERIOD` = 250, `BUZZER_HIGH` = 125
  is loudest). ArduPilot `ToneAlarm`: `period = 1e6 / frequency`, `high = period/2 * volume`.

## 11. RGB LED (pins 39–41)

- `RGB_R`, `RGB_G`, `RGB_B` [7:0]: duty 0–255 (0 = off, 255 = always on), PWM at
  48 MHz / 2^15 ≈ 1.46 kHz.
- Driven by `SB_RGB_DRV` (constant-current sinks, `SB_LED_DRV_CUR` reference) in full-current
  mode at fixed limits: **red 12 mA, green 8 mA, blue 4 mA** (hardware doc §10: red ≤ 15, green ≤
  10, blue at the lowest step). The current is not software-controllable; brightness is
  set only by the duty cycle.
- RGB0 (pin 41) = red, RGB1 (pin 40) = green, RGB2 (pin 39) = blue.

## 12. Driver checklist (QNX side)

1. Boot step (hardware doc §5): CRESET pulse, wait for CDONE.
2. Read 0x00 with 4 data bytes; expect `ICEP`. Read `VERSION`; refuse major ≠ 1.
3. Write `IRQ_STATUS = 0xFFFF` to clear `RESET`. Later, a set `RESET` bit means the FPGA
   reloaded: re-initialise.
4. Configure as in §5, then run the output loop: one burst write of `CH_VALUE[0..15]`
   (33 bytes) every loop, plus `TRIGGER` for OneShot/DShot banks.
5. Poll `STATUS`, or enable IRQs (`RCIN`, `CAP`, `SAFETY`, `WDT`, `RESET`) and use GPIO25.
6. RCIN: burst-read 0x63 (`RCIN_COUNT`), then `RCIN_DATA` × min(count, N).

---

## Changelog

| Date | Version | Change |
|---|---|---|
| 2026-11-22 | 1.0 | First version. |
