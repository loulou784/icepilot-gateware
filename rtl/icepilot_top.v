// IcePilot rev A — iCE5LP4K-SG48 top level (pins: constraints/icepilot-rev-a.pcf).
// Core clock 48 MHz, from one of:
//   - default: the internal oscillator SB_HFOSC (CLKHF_DIV 0b00). Rev A boards
//     need it: their 12 MHz oscillator on pin 35 was fitted backwards and is dead.
//     About +0.3 % fast at room temperature; the Pi measures it (CLK_CNT).
//   - ICEPILOT_PLL defined: 12 MHz on pin 35 -> SB_PLL40_PAD -> 48 MHz, for boards
//     with a working oscillator.
// SB_IO tri-state for MISO; SB_RGB_DRV + SB_LED_DRV_CUR for the status LED.
// FPGA_IRQ carries clk / 2^23 (5.72 Hz) as a clock reference. Protocol 2.1.
`default_nettype none

`ifndef BUILD_ID
`define BUILD_ID 16'h0000
`endif

module icepilot_top (
    input  wire        clk12,        // pin 35 (unused with SB_HFOSC)
    input  wire        spi_sck,      // pin 15
    input  wire        spi_mosi,     // pin 14 (IOB_32a_SPI_SO, flash SI)
    output wire        spi_miso,     // pin 17 (IOB_33b_SPI_SI, flash SO), Hi-Z while CS is high
    input  wire        spi_cs_n,     // pin 18
    output wire        fpga_irq,     // pin 19: clk / 2^23 reference (protocol 2.1)
    output wire        servo_oe,     // pin 13
    output wire [15:0] servo_ch,     // CH1..CH16 (outputs only; no pull-ups)
    input  wire        rcin,         // pin 21
    input  wire        safety_sw,    // pin 36
    output wire        safety_led,   // pin 32
    output wire        buzzer,       // pin 37
    output wire        rgb0,         // pin 41 red
    output wire        rgb1,         // pin 40 green
    output wire        rgb2          // pin 39 blue
);
    // ---------------- clock / reset ----------------
    wire clk, pll_lock;
`ifdef ICEPILOT_PLL
    localparam CLK_INTERNAL = 1'b0;
    SB_PLL40_PAD #(
        .FEEDBACK_PATH("SIMPLE"),
        .DIVR(4'b0000),          // 12 MHz / 1
        .DIVF(7'b0111111),       // x 64 = 768 MHz VCO
        .DIVQ(3'b100),           // / 16 = 48 MHz
        .FILTER_RANGE(3'b001)
    ) u_pll (
        .PACKAGEPIN(clk12),
        .PLLOUTGLOBAL(clk),
        .LOCK(pll_lock),
        .RESETB(1'b1),
        .BYPASS(1'b0)
    );
`else
    localparam CLK_INTERNAL = 1'b1;
    SB_HFOSC #(.CLKHF_DIV("0b00")) u_hfosc (   // 48 MHz
        .CLKHFPU(1'b1),
        .CLKHFEN(1'b1),
        .CLKHF(clk)
    );
    assign pll_lock = 1'b1;
`endif

    reg [3:0] rst_cnt = 4'd0;
    reg       rst     = 1'b1;
    reg [1:0] lock_s  = 2'b00;
    always @(posedge clk) begin
        lock_s <= {lock_s[0], pll_lock};
        if (!lock_s[1]) begin
            rst_cnt <= 4'd0;
            rst     <= 1'b1;
        end else if (rst_cnt != 4'hF) begin
            rst_cnt <= rst_cnt + 4'd1;
        end else
            rst <= 1'b0;
    end

    // ---------------- core ----------------
    wire       miso_d;
    wire [2:0] rgb_on;

    wire clk_ref;
    icepilot_core #(.BUILD_ID(`BUILD_ID), .CLK_INTERNAL(CLK_INTERNAL)) u_core (
        .clk(clk), .rst(rst),
        .spi_sck(spi_sck), .spi_mosi(spi_mosi), .spi_cs_n(spi_cs_n), .spi_miso(miso_d),
        .servo_oe(servo_oe), .ch_out(servo_ch),
        .rcin_pin(rcin), .safety_pin(safety_sw), .safety_led(safety_led),
        .buzzer(buzzer), .rgb_on(rgb_on), .clk_ref(clk_ref)
    );
    assign fpga_irq = clk_ref;

    // ---------------- MISO: driven only while CS is low ----------------
    SB_IO #(
        .PIN_TYPE(6'b1010_01),   // output with tri-state, simple input
        .PULLUP(1'b0)
    ) u_miso (
        .PACKAGE_PIN(spi_miso),
        .OUTPUT_ENABLE(~spi_cs_n),
        .D_OUT_0(miso_d)
    );

    // ---------------- RGB constant-current sinks ----------------
    // Full-current mode, 4 mA per bit: red 12 mA, green 8 mA, blue 4 mA (hw doc §10).
    wire led_pu;
    SB_LED_DRV_CUR u_ledcur (
        .EN(1'b1),
        .LEDPU(led_pu)
    );
    SB_RGB_DRV #(
        .CURRENT_MODE("0b0"),
        .RGB0_CURRENT("0b000111"),   // red   12 mA
        .RGB1_CURRENT("0b000011"),   // green  8 mA
        .RGB2_CURRENT("0b000001")    // blue   4 mA
    ) u_rgb (
        .RGBLEDEN(1'b1),
        .RGB0PWM(rgb_on[0]),
        .RGB1PWM(rgb_on[1]),
        .RGB2PWM(rgb_on[2]),
        .RGBPU(led_pu),
        .RGB0(rgb0),
        .RGB1(rgb1),
        .RGB2(rgb2)
    );
endmodule

`default_nettype wire
