// IcePilot rev A — 12 MHz oscillator test gateware (make osctest).
//
// For checking a newly fitted 12 MHz oscillator (pin 35) without depending
// on it: the SPI link and everything else run on the internal oscillator
// (SB_HFOSC, 48 MHz), so the Pi can always read the FPGA, dead oscillator
// or not. The oscillator feeds SB_PLL40_2_PAD: output A is the 12 MHz pad
// clock itself, output B the PLL's 48 MHz (12 MHz x 4, as the PLL build).
//
// Three free-running 32-bit counters, snapshotted together when CS falls
// (like CLK_CNT in protocol 2.1), so the Pi can compare each with its own
// clock (icepilot-osctest on the Pi):
//   0x08/0x09  HFOSC cycles, binary
//   0x0A/0x0B  12 MHz pad cycles, Gray code (crosses clock domains)
//   0x0C/0x0D  PLL output cycles, Gray code
//   0x0E       PLL lock losses since configuration
//   0x04       STATUS: bit 4 CLK_INTERNAL (1), bit 5 PLL_LOCK, bit 6 OSCTEST (1)
// ID 0x00/0x01 'ICEP', VERSION 0xF001 (a test build: ArduPilot replaces it
// with its own gateware at its next start).
//
// Outputs are safe: SERVO_OE low, channels low, buzzer off. Safety LED
// blinks at 12 MHz / 2^23 (1.43 Hz) when the oscillator runs; RGB green when
// the PLL is locked, red when not.
`default_nettype none

`ifndef BUILD_ID
`define BUILD_ID 16'h0000
`endif

module osctest_top (
    input  wire        clk12,        // pin 35
    input  wire        spi_sck,
    input  wire        spi_mosi,
    output wire        spi_miso,
    input  wire        spi_cs_n,
    output wire        fpga_irq,
    output wire        servo_oe,
    output wire [15:0] servo_ch,
    input  wire        rcin,
    input  wire        safety_sw,
    output wire        safety_led,
    output wire        buzzer,
    output wire        rgb0,
    output wire        rgb1,
    output wire        rgb2
);
    // ---------------- clocks ----------------
    wire clk;                        // 48 MHz internal oscillator: SPI and registers
    SB_HFOSC #(.CLKHF_DIV("0b00")) u_hfosc (.CLKHFPU(1'b1), .CLKHFEN(1'b1), .CLKHF(clk));

    wire c12, c48, pll_lock;
    SB_PLL40_2_PAD #(
        .FEEDBACK_PATH("SIMPLE"),
        .DIVR(4'b0000),              // 12 MHz / 1
        .DIVF(7'b0111111),           // x 64 = 768 MHz VCO
        .DIVQ(3'b100),               // / 16 = 48 MHz
        .FILTER_RANGE(3'b001)
    ) u_pll (
        .PACKAGEPIN(clk12),
        .PLLOUTGLOBALA(c12),         // the pad clock
        .PLLOUTGLOBALB(c48),         // the PLL output
        .LOCK(pll_lock),
        .RESETB(1'b1),
        .BYPASS(1'b0)
    );

    // ---------------- counters in the measured domains ----------------
    reg [31:0] n12 = 0, g12 = 0;
    always @(posedge c12) begin
        n12 <= n12 + 32'd1;
        g12 <= n12 ^ (n12 >> 1);     // one bit changes per clock
    end
    reg [31:0] n48 = 0, g48 = 0;
    always @(posedge c48) begin
        n48 <= n48 + 32'd1;
        g48 <= n48 ^ (n48 >> 1);
    end

    // ---------------- reset ----------------
    reg [3:0] rst_cnt = 4'd0;
    wire      rst = (rst_cnt != 4'hF);
    always @(posedge clk) if (rst) rst_cnt <= rst_cnt + 4'd1;

    // ---------------- synchronisers and snapshots (clk domain) ----------------
    reg [31:0] g12_s1 = 0, g12_s2 = 0, g48_s1 = 0, g48_s2 = 0;
    reg [2:0]  lock_s = 0;
    reg [15:0] lock_losses = 0;
    reg [31:0] hf = 0;
    reg [31:0] hf_snap = 0, g12_snap = 0, g48_snap = 0;
    reg [2:0]  cs_c = 3'b111;
    always @(posedge clk) begin
        g12_s1 <= g12; g12_s2 <= g12_s1;
        g48_s1 <= g48; g48_s2 <= g48_s1;
        lock_s <= {lock_s[1:0], pll_lock};
        if (lock_s[2] & ~lock_s[1] && lock_losses != 16'hFFFF)
            lock_losses <= lock_losses + 16'd1;
        hf   <= hf + 32'd1;
        cs_c <= {cs_c[1:0], spi_cs_n};
        if (cs_c[2] & ~cs_c[1]) begin
            hf_snap  <= hf;
            g12_snap <= g12_s2;
            g48_snap <= g48_s2;
        end
    end

    // ---------------- SPI registers (read only) ----------------
    wire        fetch, load, wr_en;
    wire [6:0]  fetch_addr, addr, wr_addr;
    wire [5:0]  fetch_base;
    wire [15:0] wr_data;
    reg  [15:0] rd_q;
    wire        miso_d;

    spi_slave u_spi (
        .clk(clk), .rst(rst),
        .sck_i(spi_sck), .mosi_i(spi_mosi), .cs_n_i(spi_cs_n), .miso_o(miso_d),
        .fetch(fetch), .fetch_addr(fetch_addr), .fetch_base(fetch_base), .addr(addr), .rd_word(rd_q),
        .load(load),
        .wr_en(wr_en), .wr_addr(wr_addr), .wr_data(wr_data), .err()
    );

    wire [15:0] status = {9'd0, 1'b1, lock_s[1], 1'b1, 4'd0};
    // fetch_base (address bits 6:1) is stable >= 6 clocks before the fetch,
    // so it is registered and both words of the pair are muxed ahead and the fetch only
    // picks one with address bit 0 (as in icepilot_core)
    reg [15:0] rd_even = 0, rd_odd = 0;
    reg [5:0]  base_r = 0;
    always @(posedge clk) begin
        base_r <= fetch_base;
        case (base_r)
            6'h00: begin rd_even <= 16'h4349;          rd_odd <= 16'h5045; end
            6'h01: begin rd_even <= 16'hF001;          rd_odd <= 16'h0000; end
            6'h02: begin rd_even <= status;            rd_odd <= 16'h0000; end
            6'h04: begin rd_even <= hf_snap[15:0];     rd_odd <= hf_snap[31:16]; end
            6'h05: begin rd_even <= g12_snap[15:0];    rd_odd <= g12_snap[31:16]; end
            6'h06: begin rd_even <= g48_snap[15:0];    rd_odd <= g48_snap[31:16]; end
            6'h07: begin rd_even <= lock_losses;       rd_odd <= `BUILD_ID; end
            default: begin rd_even <= 16'h0000;        rd_odd <= 16'h0000; end
        endcase
        if (fetch) rd_q <= fetch_addr[0] ? rd_odd : rd_even;
    end

    SB_IO #(.PIN_TYPE(6'b1010_01), .PULLUP(1'b0)) u_miso (
        .PACKAGE_PIN(spi_miso), .OUTPUT_ENABLE(~spi_cs_n), .D_OUT_0(miso_d));

    // ---------------- safe outputs and indicators ----------------
    assign servo_oe   = 1'b0;
    assign servo_ch   = 16'd0;
    assign buzzer     = 1'b0;
    assign fpga_irq   = n12[22];     // 12 MHz / 2^23 = 1.43 Hz
    assign safety_led = n12[22];

    wire led_pu;
    SB_LED_DRV_CUR u_ledcur (.EN(1'b1), .LEDPU(led_pu));
    SB_RGB_DRV #(
        .CURRENT_MODE("0b0"),
        .RGB0_CURRENT("0b000111"),
        .RGB1_CURRENT("0b000011"),
        .RGB2_CURRENT("0b000001")
    ) u_rgb (
        .RGBLEDEN(1'b1),
        .RGB0PWM(~lock_s[1]),        // red: not locked
        .RGB1PWM(lock_s[1]),         // green: locked
        .RGB2PWM(1'b0),
        .RGBPU(led_pu),
        .RGB0(rgb0), .RGB1(rgb1), .RGB2(rgb2)
    );
endmodule
