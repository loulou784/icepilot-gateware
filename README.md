# IcePilot rev A gateware

Gateware for the Lattice **iCE5LP4K-SG48** FPGA on the [IcePilot](https://github.com/loulou784/IcePilot)
rev A HAT for the Raspberry Pi 4. The FPGA is the I/O and safety coprocessor of the autopilot.
The same gateware serves ArduPilot (Linux or QNX) and PX4 (QNX). The Pi ↔ FPGA interface
contract is [`docs/spi-protocol.md`](docs/spi-protocol.md) (**protocol 2.2, minimal**).

## Projects that use it

Both have this repository as a git submodule and take the files in `prebuilt/`, so building
an autopilot needs no FPGA tools.

| Project | Submodule | Driver | Use |
|---|---|---|---|
| [ArduPilot fork](https://github.com/loulou784/ardupilot), branch `qnx-shared-gateware` | `modules/icepilot-gateware` | `libraries/AP_IcePilot` | embeds the bitstream, and rewrites the FPGA's flash at startup if the FPGA reports another `VERSION` or `BUILD_ID` |
| [PX4 fork](https://github.com/loulou784/PX4-Autopilot), branch `qnx` | `boards/icepilot/hat/icepilot_fpga/gateware` | `boards/icepilot/hat/icepilot_fpga` | has `icepilot.bin` built in, and writes it to the flash at startup if the FPGA reports another `VERSION` or `BUILD_ID`. The CAN driver must be stopped for that, because it uses the same SPI bus |

To release a change:

1. Change the sources, and `VERSION` in `rtl/icepilot_core.v` with `docs/spi-protocol.md` if
   the interface changes. The drivers accept any 2.x.
2. Run `make sim`, then `make prebuilt`, and commit the sources and `prebuilt/` together.
   `make check-prebuilt` tells if they belong together.
3. Move the submodule to the new commit in both projects, in the same way.

What it does:

| Function | Implementation |
|---|---|
| Clock | internal oscillator `SB_HFOSC` 48 MHz (`CLKHF_DIV 0b00`), default: rev A's 12 MHz oscillator is dead. `make pll`: 12 MHz (pin 35) → `SB_PLL40_PAD` → 48 MHz (DIVR 0, DIVF 63, DIVQ 4, FILTER_RANGE 1) |
| Clock measurement | 32-bit core-clock counter `CLK_CNT` (snapshot at CS↓), `STATUS.CLK_INTERNAL`; `FPGA_IRQ` = clock / 2²³ (5.72 Hz) as a reference. The driver scales all times by the measured clock |
| SPI slave | Pi SPI6 CE0, mode 0, ≤ 8 MHz, 16-bit little-endian registers, auto-increment. MOSI = pin 14, MISO = pin 17 (Hi-Z while CS is high) |
| Servo outputs | 16 channels, fixed 50 Hz PWM, width in µs (0 = no pulse) |
| `SERVO_OE` | low until the Pi has written a channel value **and** set `CONTROL.OUT_EN`, and while the watchdog is tripped |
| Watchdog | 100 ms without a channel write → all pulses stop and `SERVO_OE` drops until the next write |
| RC input | PPM decoded in the FPGA, up to 16 channels, channel count + frame counter |
| Safety button | 16 ms debounce, readable in `STATUS` |
| Safety LED, RGB LED | on/off from the `LEDS` register. With no commands (before the first channel write, or watchdog tripped) the safety LED breathes, ~3 s cycle, and the RGB LED and buzzer are off. RGB via `SB_RGB_DRV` + `SB_LED_DRV_CUR`, red 12 mA, green 8 mA, blue 4 mA |
| Buzzer | 50 % square wave at the period in `BUZZER` (100 Hz–20 kHz); silent otherwise, never left high |

Not in protocol 2.x: DShot/OneShot, per-bank rates, GPIO or capture modes, SBUS/CRSF
UART RCIN, interrupts (pin 19 carries the clock reference). Version 1.0 of the protocol described these. It was
never implemented, and its history is kept in git (`d9fbc7c`).

## Layout

```
constraints/icepilot-rev-a.pcf   pin constraints (from the schematic)
docs/spi-protocol.md             interface contract (register map, timing, behaviour)
rtl/icepilot_top.v               top level: SB_HFOSC (or PLL with ICEPILOT_PLL), reset, MISO SB_IO, RGB driver
rtl/icepilot_core.v              registers, PWM, watchdog, PPM, button, LEDs, buzzer
rtl/spi_slave.v                  oversampled mode-0 SPI slave
rtl/blink_top.v                  bring-up blink bitstream (no PLL)
sim/                             iverilog testbenches
prebuilt/                        bitstreams and IDs for ArduPilot and PX4 (make prebuilt)
scripts/pnr-sweep.sh             place and route with a seed sweep and a timing margin
bringup/                         rev A bring-up sources (2026-12-08): icepilot_hfosc.v (first
                                 internal-oscillator top), icepilot_button_rgb_test.v (LED/button/
                                 buzzer test bitstream) and its testbench, PLL and pin diagnostics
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

- `make` → `build/icepilot.bin` and `build/icepilot.id` (`VERSION BUILD_ID`, hex), internal
  oscillator. `make pll` → `build/icepilot_pll.bin` / `.id`, 12 MHz oscillator + PLL.
- Place and route tries seeds 1–12 (`SEEDS`) and keeps the first that reaches 50.4 MHz
  (`FREQ_TARGET`, 48 MHz + 5 %: the internal oscillator runs fast, and seed 1 once missed
  48 MHz). It prints the utilisation, the seed and the Fmax.
- `BUILD_ID` (register 0x0F) is 16 bits of a SHA-1 of the RTL, the constraints and the clock
  option, so any change to them gives a new ID, committed or not.
- `make prebuilt` builds both designs and copies them to `prebuilt/`.
- `make blink` → `build/blink.bin`.
- `make osctest` → `build/osctest.bin`, a test of the 12 MHz oscillator.
- `make sim` runs every testbench (about 5 minutes; `make -j5 sim` runs them in parallel).

Current results (protocol 2.2, yosys 0.71, nextpnr 0.11.1):

| Build | Logic cells | Seed | Fmax | VERSION BUILD_ID |
|---|---|---|---|---|
| `make` (SB_HFOSC) | 2203 / 3520 (62 %) | 1 | 53.49 MHz | `0202 4929` |
| `make pll` | 2152 / 3520 (61 %) | 3 | 53.66 MHz | `0202 c7e3` |

Both use 27 / 39 I/O, no EBR, and the RGB_DRV and LED_DRV_CUR.

## Testbenches

| Test | Checks |
|---|---|
| `tb_spi` | ID burst reads `ICEP`, VERSION 0x0202/BUILD_ID/reset values, `STATUS.CLK_INTERNAL`, `CLK_CNT` counts 4800 ± 2 clocks between two reads 100 µs apart, `FPGA_IRQ` = counter bit 22, 40 SCRATCH write/read pairs at random SCK phase against the 48 MHz clock (8 MHz, MISO sampled 5 ns before SCK rises, 8 ns pad delay modelled), 16-register burst write + read-back, MISO Hi-Z when CS is high, half-register writes discarded, read-only registers ignore writes, 1 MHz operation |
| `tb_pwm` | `SERVO_OE` held low until values are written, pulse widths 1000/1500/2000 µs (±10 ns), 20 000 µs period, all channels start together, value 0 never pulses, `OUT_EN = 0` drops `SERVO_OE` |
| `tb_wdt` | not tripped before the first write, trips 100–101 ms after the last channel write, `STATUS` bits, no pulses and `SERVO_OE` low while tripped, both resume after a write |
| `tb_ppm` | 8-channel PPM of both polarities, 16 channels, values ±1 µs, channel count and frame counter (published 2.7 ms after the frame's last edge), a frame with an out-of-range slot is rejected and the next good one is counted |
| `tb_notify` | button debounce (bounce and 5 ms glitch filtered), LED/RGB pins (after a channel write) and read-back, buzzer 250 µs period at 50 %, silent at 0 and out-of-range periods |
| `tb_breathe` | safety LED breathes before the first write (dim → ~25 % → ≥ 90 % → dark over one fade, 1 ms steps), follows `LEDS` while writes arrive, breathes again and `SERVO_OE` low after a watchdog trip; RGB LED off and buzzer silent with no commands, back after a write |
| `tb_osctest` | the oscillator test bitstream (`bringup/osctest_top.v`): counters of the three clocks, and a stopped 12 MHz oscillator |

## Flashing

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
3. Flash `build/icepilot.bin`. Read 4 bytes at register 0: `ICEP`. Read `VERSION` = `0x0202`.
   Write and read `SCRATCH`. Check that the CAN chip on CE1 still answers.
4. Write `CH1..16`, then `CONTROL = 1`: 50 Hz pulses on all 16 header pins (scope).
   Stop writing: the pulses stop after 100 ms.
5. PPM receiver on RCIN: `RCIN_STATUS` frame counter advances, `RCIN_CH*` follow the sticks.
6. Button → `STATUS` bit 0 (pressed = 1). `LEDS`: safety LED and the R/G/B colours
   (pin 41 must be red). `BUZZER = 250`: 4 kHz tone.

## Hardware status (rev A, 2026-12-08)

- The 12 MHz oscillator was fitted backwards and is dead (pin 35 stuck): use the default
  internal-oscillator build. It measured 48.13–48.15 MHz at room temperature (+0.3 %).
- Proven on the board with the bring-up build: configuration from flash in 49 ms, SPI link
  0/4000 errors at 1 and 7.8 MHz, MOSI = pin 14 / MISO = pin 17.
- After configuring, the iCE40 leaves the flash in deep power-down: a reflash tool must send
  RES (`0xAB`) before any other command.

## Hardware checks still open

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
