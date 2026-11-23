# IcePilot rev A gateware

Gateware for the Lattice **iCE5LP4K-SG48** on the IcePilot rev A HAT (Raspberry Pi 4,
QNX SDP 8, ArduPilot Rover). The hardware is described in
`~/Documents/icepilot-rev-a-hardware.md`; the Pi ↔ FPGA interface contract is
[`docs/spi-protocol.md`](docs/spi-protocol.md) (**protocol 2.0, minimal**).

What it does:

| Function | Implementation |
|---|---|
| Clock | 12 MHz (pin 35) → `SB_PLL40_PAD` → 48 MHz (DIVR 0, DIVF 63, DIVQ 4, FILTER_RANGE 1) |
| SPI slave | Pi SPI6 CE0, mode 0, ≤ 8 MHz, 16-bit little-endian registers, auto-increment. MOSI = pin 14, MISO = pin 17 (Hi-Z while CS is high) |
| Servo outputs | 16 channels, fixed 50 Hz PWM, width in µs (0 = no pulse) |
| `SERVO_OE` | low until the Pi has written a channel value **and** set `CONTROL.OUT_EN` |
| Watchdog | 100 ms without a channel write → all pulses stop until the next write |
| RC input | PPM decoded in the FPGA, up to 16 channels, channel count + frame counter |
| Safety button | 16 ms debounce, readable in `STATUS` |
| Safety LED, RGB LED | on/off from the `LEDS` register. RGB via `SB_RGB_DRV` + `SB_LED_DRV_CUR`, red 12 mA, green 8 mA, blue 4 mA |
| Buzzer | 50 % square wave at the period in `BUZZER` (100 Hz–20 kHz); silent otherwise, never left high |

Not in protocol 2.0: DShot/OneShot, per-bank rates, GPIO or capture modes, SBUS/CRSF
UART RCIN, IRQ (pin 19 is driven low). Version 1.0 of the protocol described these. It was
never implemented, and its history is kept in git (`d9fbc7c`).

## Layout

```
constraints/icepilot-rev-a.pcf   pin constraints (written from hardware doc §6 + schematic correction)
docs/spi-protocol.md             interface contract (register map, timing, behaviour)
rtl/icepilot_top.v               top level: PLL, reset, MISO SB_IO, RGB driver
rtl/icepilot_core.v              registers, PWM, watchdog, PPM, button, LEDs, buzzer
rtl/spi_slave.v                  oversampled mode-0 SPI slave
rtl/blink_top.v                  bring-up blink bitstream (no PLL)
sim/                             iverilog testbenches
Makefile
```

## Build

Tools: yosys, nextpnr-ice40, icepack, iverilog. The OSS CAD Suite is installed in user
space at `~/.local/opt/oss-cad-suite` (release 2026-11-22), and the Makefile puts it on
`PATH` by itself. To reinstall it:

```bash
mkdir -p ~/.local/opt && cd ~/.local/opt && curl -L https://github.com/YosysHQ/oss-cad-suite-build/releases/download/2026-11-22/oss-cad-suite-linux-x64-20261122.tgz | tar xz
```

Then:

```bash
make
```

```bash
make blink
```

```bash
make sim
```

- `make` → `build/icepilot.bin`. It prints the utilisation and the post-route Fmax, and
  fails if 48 MHz is not met.
- `make blink` → `build/blink.bin`.
- `make sim` runs every testbench (about 5 minutes; `make -j5 sim` runs them in parallel).

Current results (yosys 0.71, nextpnr 0.11.1, seed 1):

| Resource | Used |
|---|---|
| Logic cells | 1876 / 3520 (53 %) — 1138 LUT4 |
| EBR | 0 / 20 |
| I/O | 27 / 39 |
| PLL, RGB_DRV, LED_DRV_CUR | 1 / 1 each |
| Fmax (48 MHz clock) | 50.6 MHz (seeds 2–4: 49.5–50.3 MHz) |

## Testbenches

| Test | Checks |
|---|---|
| `tb_spi` | ID burst reads `ICEP`, VERSION/BUILD_ID/reset values, 40 SCRATCH write/read pairs at random SCK phase against the 48 MHz clock (8 MHz, MISO sampled 5 ns before SCK rises, 8 ns pad delay modelled), 16-register burst write + read-back, MISO Hi-Z when CS is high, half-register writes discarded, read-only registers ignore writes, 1 MHz operation |
| `tb_pwm` | `SERVO_OE` held low until values are written, pulse widths 1000/1500/2000 µs (±10 ns), 20 000 µs period, all channels start together, value 0 never pulses, `OUT_EN = 0` drops `SERVO_OE` |
| `tb_wdt` | not tripped before the first write, trips 100–101 ms after the last channel write, `STATUS` bits, no pulses while tripped, resumes after a write |
| `tb_ppm` | 8-channel PPM of both polarities, 16 channels, values ±1 µs, channel count and frame counter (published 2.7 ms after the frame's last edge), a frame with an out-of-range slot is rejected and the next good one is counted |
| `tb_notify` | button debounce (bounce and 5 ms glitch filtered), LED/RGB pins and read-back, buzzer 250 µs period at 50 %, silent at 0 and out-of-range periods |

## Flashing (hardware doc §5)

The bitstream goes to the MX25L3233F config flash at address 0, programmed by the Pi
over SPI6 with GPIO16 as chip select.

1. **Hold the FPGA in reset:** GPIO6 (`FPGA_CRESET`) low. This tri-states the FPGA's
   SPI pins.
2. Keep SPI6 CE0 (GPIO18) and CE1 (GPIO27, CAN) high. Drive GPIO16 as the flash CS#.
3. Erase, program and verify `icepilot.bin` (or `blink.bin`) at offset 0 with standard
   SPI-NOR commands. Read the JEDEC ID first: expect `C2 20 16`.
4. Put GPIO16 high (or make it an input). **It must not be low when CRESET is released**,
   otherwise the FPGA waits in SPI-slave configuration mode.
5. Release GPIO6, then wait for GPIO17 (`FPGA_CDONE`) high (typically < 100 ms; time out
   at 500 ms, retry once).
6. Return GPIO18–21 to SPI6 and start the driver.

On every boot, do the same reload: GPIO19/20/21 and GPIO16 as inputs, GPIO6 low ≥ 1 ms,
then high, then wait for CDONE. Power-rail order is not guaranteed.

From a Linux PC with a flasher wired to the flash, `iceprog build/icepilot.bin` does the
same (hold CRESET low while programming).

## Bring-up order

1. Rails `+5V`, `+3V3`, `+3V3_SENS`, `+1V2`.
2. **Blink:** flash `build/blink.bin`, pulse CRESET, check CDONE goes high. The safety LED
   blinks at 1 Hz and the RGB LED cycles red → green → blue, 1 s each, at 4 mA. Servo OE,
   buzzer and IRQ are low.
3. Flash `build/icepilot.bin`. Read 4 bytes at register 0: `ICEP`. Read `VERSION` = `0x0200`.
   Write and read `SCRATCH`. Check that the CAN chip on CE1 still answers.
4. Write `CH1..16`, then `CONTROL = 1`: 50 Hz pulses on all 16 header pins (scope).
   Stop writing: the pulses stop after 100 ms.
5. PPM receiver on RCIN: `RCIN_STATUS` frame counter advances, `RCIN_CH*` follow the sticks.
6. Button → `STATUS` bit 0 (pressed = 1). `LEDS`: safety LED and the R/G/B colours
   (pin 41 must be red). `BUZZER = 250`: 4 kHz tone.

## Hardware checks still open

Nothing has run on hardware; no board is fitted yet.

- **MOSI/MISO pins:** the constraints use MOSI = pin 14 and MISO = pin 17, following the
  schematic correction (the first hand-off doc had them swapped). Confirm with the ID read.
- **PLL input:** pin 35 is used with `SB_PLL40_PAD`. nextpnr accepts it; check that the
  PLL locks on the board (the core is held in reset until LOCK).
- **SPI at 8 MHz:** the MISO timing margin is about 30 ns at 8 MHz (≈ 95 ns from the SCK
  edge to valid data, including an assumed 8 ns pad + trace delay). Check with a scope,
  or start at 4 MHz.
- **TXS0108E:** the channels are driven push-pull through the auto-direction translators.
  Check the edges at the header for both voltage-jumper settings (3.3 V / 5 V).
- **RGB currents** (12/8/4 mA) and the blue LED headroom (~0.3 V): check brightness and colour.
- **Buzzer** loudness near 4 kHz; check that the output is low while `BUZZER` = 0.
- **Safety button** polarity (pressed = 1) on the on-board button and on GPS1 pin 6.
- **PPM** with a real receiver (both polarities are supported).
- **Reset state:** before configuration the board pull-downs keep `SERVO_OE`, the buzzer, the
  LED gates and IRQ low. Check that nothing twitches during a reload.
