# IcePilot rev A gateware — iCE5LP4K-SG48
#
#   make         build/icepilot.bin  (synthesis, place & route, timing, bitstream)
#   make blink   build/blink.bin     (bring-up blink bitstream, 12 MHz, no PLL)
#   make sim     run all iverilog testbenches
#   make clean
#
# Tools: yosys, nextpnr-ice40, icepack, iverilog/vvp.
# The OSS CAD Suite in ~/.local/opt/oss-cad-suite is used if present.

OSS_CAD ?= $(HOME)/.local/opt/oss-cad-suite
ifneq ($(wildcard $(OSS_CAD)/bin/yosys),)
export PATH := $(OSS_CAD)/bin:$(PATH)
endif

PCF      := constraints/icepilot-rev-a.pcf
DEVICE   := --u4k --package sg48
FREQ     := 48
SEED     ?= 1
BUILD    := build

CORE_SRC := rtl/icepilot_core.v rtl/spi_slave.v
TOP_SRC  := rtl/icepilot_top.v $(CORE_SRC)

# Low 16 bits of the git commit, readable in BUILD_ID (0x0F)
BUILD_ID ?= $(shell git rev-parse HEAD 2>/dev/null | cut -c1-4)
ifeq ($(BUILD_ID),)
BUILD_ID := 0000
endif

.PHONY: all blink sim clean report
all: $(BUILD)/icepilot.bin report

$(BUILD):
	mkdir -p $@

# ---------------------------------------------------------------- main design
$(BUILD)/icepilot.json: $(TOP_SRC) | $(BUILD)
	yosys -q -l $(BUILD)/yosys.log -p "read_verilog -DBUILD_ID=16'h$(BUILD_ID) $(TOP_SRC); \
	    synth_ice40 -top icepilot_top -json $@"

$(BUILD)/icepilot.asc: $(BUILD)/icepilot.json $(PCF)
	nextpnr-ice40 $(DEVICE) --pcf $(PCF) --json $< --asc $@ --freq $(FREQ) \
	    --seed $(SEED) --log $(BUILD)/nextpnr.log --report $(BUILD)/nextpnr-report.json -q

$(BUILD)/icepilot.bin: $(BUILD)/icepilot.asc
	icepack $< $@

report: $(BUILD)/icepilot.asc
	@echo "---- utilisation (nextpnr) ----"
	@grep -E "^Info:[[:space:]]+(ICESTORM_LC|ICESTORM_RAM|SB_IO|ICESTORM_PLL|SB_RGB_DRV|SB_LED_DRV_CUR):" $(BUILD)/nextpnr.log | head -n 6
	@grep -E "^ +[0-9]+ +SB_LUT4" $(BUILD)/yosys.log | tail -n 1 | sed 's/^ */LUT4 (yosys): /'
	@echo "---- timing (after routing) ----"
	@grep "Max frequency for clock 'clk'" $(BUILD)/nextpnr.log | tail -n 1
	@if grep "Max frequency for clock 'clk'" $(BUILD)/nextpnr.log | tail -n 1 | grep -q FAIL; then echo "TIMING FAILED"; exit 1; fi

# ---------------------------------------------------------------- blink
blink: $(BUILD)/blink.bin

$(BUILD)/blink.json: rtl/blink_top.v | $(BUILD)
	yosys -q -l $(BUILD)/yosys-blink.log -p "read_verilog rtl/blink_top.v; synth_ice40 -top blink_top -json $@"

$(BUILD)/blink.asc: $(BUILD)/blink.json $(PCF)
	nextpnr-ice40 $(DEVICE) --pcf $(PCF) --pcf-allow-unconstrained --json $< --asc $@ \
	    --freq 12 --log $(BUILD)/nextpnr-blink.log -q

$(BUILD)/blink.bin: $(BUILD)/blink.asc
	icepack $< $@

# ---------------------------------------------------------------- simulation
TESTS := tb_spi tb_pwm tb_wdt tb_ppm tb_notify

sim: $(addprefix $(BUILD)/,$(addsuffix .pass,$(TESTS)))
	@echo "All $(words $(TESTS)) testbenches passed."

$(BUILD)/%.vvp: sim/%.v sim/tb_common.vh $(CORE_SRC) | $(BUILD)
	iverilog -g2005 -Wall -Wno-timescale -I sim -o $@ $< $(CORE_SRC)

$(BUILD)/%.pass: $(BUILD)/%.vvp
	@echo "== $*"
	@cd $(BUILD) && vvp -n $*.vvp | tee $*.log
	@grep -q "^PASS" $(BUILD)/$*.log && ! grep -q "^FAIL" $(BUILD)/$*.log
	@touch $@

clean:
	rm -rf $(BUILD)
