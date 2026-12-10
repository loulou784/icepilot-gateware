# IcePilot rev A gateware — iCE5LP4K-SG48
#
#   make         build/icepilot.bin      core clock from the internal oscillator (SB_HFOSC),
#                                        for rev A boards (their 12 MHz oscillator is dead)
#   make pll     build/icepilot_pll.bin  core clock from the 12 MHz oscillator + PLL
#   make blink   build/blink.bin         bring-up blink bitstream (12 MHz, no PLL)
#   make sim     run all iverilog testbenches
#   make clean
#
# Each bitstream comes with a .id file, "VERSION BUILD_ID" in hex, that the
# ArduPilot driver compares with the FPGA's registers to decide whether to reflash.
#
# Tools: yosys, nextpnr-ice40, icepack, iverilog/vvp.
# The OSS CAD Suite in ~/.local/opt/oss-cad-suite is used if present.

OSS_CAD ?= $(HOME)/.local/opt/oss-cad-suite
ifneq ($(wildcard $(OSS_CAD)/bin/yosys),)
export PATH := $(OSS_CAD)/bin:$(PATH)
endif

PCF      := constraints/icepilot-rev-a.pcf
DEVICE   := --u4k --package sg48
# Place and route aims at 48 MHz + 5 %: the internal oscillator runs a little
# fast and drifts with temperature, and seed 1 once missed 48 MHz. Seeds are
# tried in order until one reaches the target.
FREQ_TARGET ?= 50.4
SEEDS    ?= 1 2 3 4 5 6 7 8 9 10 11 12
BUILD    := build

CORE_SRC := rtl/icepilot_core.v rtl/spi_slave.v
TOP_SRC  := rtl/icepilot_top.v $(CORE_SRC)
VERSION  := $(shell sed -nE "s/.*localparam \[15:0\] VERSION = 16'h([0-9A-Fa-f]{4}).*/\1/p" rtl/icepilot_core.v)

# BUILD_ID (register 0x0F): 16 bits of a hash of everything that goes into the
# bitstream (sources, constraints, clock option). A change gives a new ID even
# before it is committed, and the same sources always give the same ID.
build_id = $(shell (cat $(TOP_SRC) $(PCF); echo "$(1)") | sha1sum | cut -c1-4)
BUILD_ID_HFOSC := $(call build_id,HFOSC)
BUILD_ID_PLL   := $(call build_id,PLL)

.PHONY: all pll blink sim clean report report-pll
all: $(BUILD)/icepilot.bin $(BUILD)/icepilot.id report
pll: $(BUILD)/icepilot_pll.bin $(BUILD)/icepilot_pll.id report-pll

$(BUILD):
	mkdir -p $@

# ---------------------------------------------------------------- main design
$(BUILD)/icepilot.json: $(TOP_SRC) $(PCF) | $(BUILD)
	yosys -q -l $(BUILD)/yosys.log -p "read_verilog -DBUILD_ID=16'h$(BUILD_ID_HFOSC) $(TOP_SRC); \
	    synth_ice40 -top icepilot_top -json $@"

$(BUILD)/icepilot_pll.json: $(TOP_SRC) $(PCF) | $(BUILD)
	yosys -q -l $(BUILD)/yosys-pll.log -p "read_verilog -DICEPILOT_PLL -DBUILD_ID=16'h$(BUILD_ID_PLL) $(TOP_SRC); \
	    synth_ice40 -top icepilot_top -json $@"

$(BUILD)/icepilot.asc $(BUILD)/icepilot_pll.asc: $(BUILD)/%.asc: $(BUILD)/%.json $(PCF) scripts/pnr-sweep.sh
	scripts/pnr-sweep.sh $< $@ $(PCF) $(FREQ_TARGET) $(BUILD)/nextpnr-$* $(SEEDS)

$(BUILD)/icepilot.bin $(BUILD)/icepilot_pll.bin: $(BUILD)/%.bin: $(BUILD)/%.asc
	icepack $< $@

$(BUILD)/icepilot.id: $(BUILD)/icepilot.bin
	echo "$(VERSION) $(BUILD_ID_HFOSC)" > $@

$(BUILD)/icepilot_pll.id: $(BUILD)/icepilot_pll.bin
	echo "$(VERSION) $(BUILD_ID_PLL)" > $@

define report_cmd
	@echo "---- $(1): utilisation (nextpnr) ----"
	@grep -E "^Info:[[:space:]]+(ICESTORM_LC|ICESTORM_RAM|SB_IO|ICESTORM_PLL|ICESTORM_HFOSC|SB_RGB_DRV|SB_LED_DRV_CUR):" $(BUILD)/nextpnr-$(1).log | head -n 7
	@echo "---- $(1): timing after routing, seed $$(cat $(BUILD)/$(1).asc.seed) ----"
	@grep "Max frequency for clock" $(BUILD)/nextpnr-$(1).log | tail -n 1
	@echo "---- $(1): VERSION BUILD_ID = $$(cat $(BUILD)/$(1).id)"
endef

report: $(BUILD)/icepilot.asc $(BUILD)/icepilot.id
	$(call report_cmd,icepilot)

report-pll: $(BUILD)/icepilot_pll.asc $(BUILD)/icepilot_pll.id
	$(call report_cmd,icepilot_pll)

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
TESTS := tb_spi tb_pwm tb_wdt tb_ppm tb_notify tb_breathe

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
