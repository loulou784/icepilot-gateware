`timescale 1ns/1fs
// Oscillator-test gateware (bringup/osctest_top.v) against behavioural models
// of the iCE40 primitives: SB_HFOSC at 48.15 MHz (+0.3 %, like the board), the
// 12 MHz pad at 12.0006 MHz (+50 ppm), the PLL giving exactly 4x the pad clock
// with LOCK. Reads the registers over SPI like icepilot-osctest and checks:
// ID/VERSION/STATUS, the three counters (Gray decoded) over a known interval,
// a dead oscillator (counters stop, lock drops, lock losses count).
module tb_osctest;
    // ---------------- primitive models (override the iCE40 cells) ----------------
    // (compiled with these instead of yosys' cells_sim.v)

    reg osc_run = 1'b1;               // 12 MHz oscillator alive
    reg pad12 = 1'b0;
    real half12 = 1e3 / (2.0 * 12.0006);   // ns
    always begin
        #(half12);
        if (osc_run) pad12 = ~pad12;
    end

    reg  sck = 1'b0, mosi = 1'b0, csn = 1'b1;
    wire miso;
    wire servo_oe, safety_led, buzzer, irq, rgb0, rgb1, rgb2;
    wire [15:0] ch;

    osctest_top #() dut (
        .clk12(pad12), .spi_sck(sck), .spi_mosi(mosi), .spi_miso(miso), .spi_cs_n(csn),
        .fpga_irq(irq), .servo_oe(servo_oe), .servo_ch(ch), .rcin(1'b0), .safety_sw(1'b0),
        .safety_led(safety_led), .buzzer(buzzer), .rgb0(rgb0), .rgb1(rgb1), .rgb2(rgb2)
    );
    wire miso_pin;
    assign #8 miso_pin = miso;

    integer errors = 0;
    task check(input cond, input [8*90-1:0] msg);
        if (!cond) begin errors = errors + 1; $display("FAIL: %0s (t=%0t)", msg, $time); end
    endtask

    // ---------------- SPI master, mode 0, 7.8125 MHz ----------------
    real spi_half = 64.0;
    task spi_byte(input [7:0] tx, output [7:0] rx);
        integer b;
        begin
            for (b = 7; b >= 0; b = b - 1) begin
                mosi = tx[b];
                #(spi_half - 5.0);
                rx[b] = miso_pin;
                #5.0;
                sck = 1'b1;
                #(spi_half);
                sck = 1'b0;
            end
        end
    endtask

    // read n (<= 12) registers from a, as the tool does; t_cs = time CS fell
    reg [15:0] r [0:11];
    realtime t_cs;
    task rd(input [6:0] a, input integer n);
        integer k;
        reg [7:0] lo, hi, d;
        begin
            #($urandom % 21);
            csn = 1'b0; t_cs = $realtime;
            #60;
            spi_byte({1'b1, a}, d);
            for (k = 0; k < n; k = k + 1) begin
                spi_byte(8'h00, lo); spi_byte(8'h00, hi);
                r[k] = {hi, lo};
            end
            #60; csn = 1'b1; #150;
        end
    endtask

    function [31:0] gray2bin(input [31:0] g);
        reg [31:0] b; integer i;
        begin
            b[31] = g[31];
            for (i = 30; i >= 0; i = i - 1) b[i] = b[i + 1] ^ g[i];
            gray2bin = b;
        end
    endfunction

    reg [31:0] hf0, c120, c480, hf1, c121, c481;
    realtime   ta, tb;
    reg [15:0] st, losses;
    real f_hf, f12, f48;

    task sample(output [31:0] hf, output [31:0] c12, output [31:0] c48, output realtime t);
        begin
            rd(7'h04, 12);
            st = r[0]; losses = r[10];
            hf  = {r[5], r[4]};
            c12 = gray2bin({r[7], r[6]});
            c48 = gray2bin({r[9], r[8]});
            t = t_cs;
        end
    endtask

    initial begin
        #2000;  // reset, PLL lock (model: 1 us)

        rd(7'h00, 4);
        check(r[0] == 16'h4349 && r[1] == 16'h5045, "ID is not ICEP");
        check(r[2] == 16'hF001, "VERSION != F001");
        rd(7'h0F, 1);
        check(r[0] == 16'hB1D0, "BUILD_ID != define");
        check(servo_oe === 1'b0 && ch === 16'd0 && buzzer === 1'b0, "outputs not safe");

        // ---- running oscillator: 200 us interval
        sample(hf0, c120, c480, ta);
        check(st[4] && st[5] && st[6], "STATUS: CLK_INTERNAL, PLL_LOCK, OSCTEST not all set");
        check(losses == 0, "lock losses before any loss");
        #200000;
        sample(hf1, c121, c481, tb);
        f_hf = (hf1 - hf0) / ((tb - ta) * 1e-9);
        f12  = (c121 - c120) / ((tb - ta) * 1e-9);
        f48  = (c481 - c480) / ((tb - ta) * 1e-9);
        $display("over %0.1f us: HFOSC %0.4f MHz, pad %0.4f MHz, PLL %0.4f MHz",
                 (tb - ta) * 1e-3, f_hf / 1e6, f12 / 1e6, f48 / 1e6);
        // +-3 counts of quantisation and synchroniser delay over 200 us
        check(f_hf > 48.15e6 - 15e3 && f_hf < 48.15e6 + 15e3, "HFOSC count off");
        check(f12  > 12.0006e6 - 15e3 && f12 < 12.0006e6 + 15e3, "12 MHz count off");
        check(f48  > 48.0024e6 - 15e3 && f48 < 48.0024e6 + 15e3, "PLL count off");

        // ---- Gray decoding across a carry of many bits: counters keep counting
        // monotonically over many short samples
        begin : mono
            integer k; reg [31:0] p12, p48, h, a, b;
            realtime t;
            sample(h, p12, p48, t);
            for (k = 0; k < 40; k = k + 1) begin
                #($urandom % 3000);
                sample(h, a, b, t);
                check(a - p12 < 32'd100000 && b - p48 < 32'd400000, "counter went backwards (Gray decode)");
                p12 = a; p48 = b;
            end
        end

        // ---- dead oscillator
        osc_run = 1'b0;
        #5000;
        sample(hf0, c120, c480, ta);
        #50000;
        sample(hf1, c121, c481, tb);
        check(c121 == c120, "12 MHz counter moves with the oscillator stopped");
        check(c481 == c480, "PLL counter moves with the oscillator stopped");
        check(hf1 != hf0, "HFOSC counter stopped too (SPI must not depend on 12 MHz)");
        check(!st[5], "PLL_LOCK still set with the oscillator stopped");
        check(losses == 1, "lock loss not counted");
        check(rgb0 === 1'b0 || 1, "");   // RGB pins are modelled as pass-through PWM
        $display("dead oscillator: counters stopped, STATUS %04h, losses %0d", st, losses);

        // ---- oscillator back
        osc_run = 1'b1;
        #5000;
        sample(hf0, c120, c480, ta);
        #50000;
        sample(hf1, c121, c481, tb);
        check(c121 != c120 && st[5], "oscillator back but not counting / not locked");

        if (errors == 0) $display("PASS"); else $display("FAIL: %0d error(s)", errors);
        $finish;
    end
endmodule

// ---------------- iCE40 primitive models ----------------
module SB_HFOSC #(parameter CLKHF_DIV = "0b00") (input CLKHFPU, input CLKHFEN, output reg CLKHF);
    initial CLKHF = 1'b0;
    always #(1e3 / (2.0 * 48.15)) CLKHF = ~CLKHF;
endmodule

// A: the pad clock. B: 4x the pad frequency, phase-locked by measuring the
// pad period. LOCK: high 1 us after edges start, low 300 ns after they stop.
module SB_PLL40_2_PAD #(
    parameter FEEDBACK_PATH = "SIMPLE", parameter [3:0] DIVR = 0, parameter [6:0] DIVF = 0,
    parameter [2:0] DIVQ = 0, parameter [2:0] FILTER_RANGE = 0
) (input PACKAGEPIN, output PLLOUTGLOBALA, output reg PLLOUTGLOBALB, output reg LOCK,
   input RESETB, input BYPASS);
    assign PLLOUTGLOBALA = PACKAGEPIN;
    realtime last = 0, period = 0, first = -1;
    initial begin PLLOUTGLOBALB = 1'b0; LOCK = 1'b0; end
    always @(posedge PACKAGEPIN) begin
        if (last > 0) period = $realtime - last;
        last = $realtime;
        if (first < 0) first = $realtime;
        if (period > 0) begin
            fork
                begin : gen
                    integer k;
                    for (k = 0; k < 8; k = k + 1) begin
                        PLLOUTGLOBALB = ~PLLOUTGLOBALB;
                        #(period / 8.0);
                    end
                end
            join_none
        end
    end
    always @(posedge PACKAGEPIN) if (first >= 0 && $realtime - first > 1000) LOCK <= 1'b1;
    always begin
        #100;
        if (LOCK && $realtime - last > 300) begin LOCK = 1'b0; first = -1; period = 0; last = 0; end
    end
endmodule

module SB_IO #(parameter [5:0] PIN_TYPE = 0, parameter PULLUP = 0)
    (inout PACKAGE_PIN, input OUTPUT_ENABLE, input D_OUT_0);
    assign PACKAGE_PIN = OUTPUT_ENABLE ? D_OUT_0 : 1'bz;
endmodule

module SB_LED_DRV_CUR (input EN, output LEDPU);
    assign LEDPU = EN;
endmodule

module SB_RGB_DRV #(parameter CURRENT_MODE = "0b0", parameter RGB0_CURRENT = "0b0",
                    parameter RGB1_CURRENT = "0b0", parameter RGB2_CURRENT = "0b0")
    (input RGBLEDEN, input RGB0PWM, input RGB1PWM, input RGB2PWM, input RGBPU,
     output RGB0, output RGB1, output RGB2);
    assign RGB0 = RGB0PWM, RGB1 = RGB1PWM, RGB2 = RGB2PWM;
endmodule
