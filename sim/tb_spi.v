`timescale 1ns/1fs
// SPI framing: ID burst, VERSION, scratch R/W at random phases, burst write
// and read-back of CH1..16, MISO tri-state, reserved reads, half-register writes.
module tb_spi;
`include "tb_common.vh"

    reg [15:0] v, w;
    reg [31:0] c0, c1;
    real       t0, t1, cyc;
    reg [7:0]  b0, b1, b2, b3, d;
    integer i;

    initial begin
        reset_dut;

        check(miso_pin === 1'bz, "MISO not Hi-Z while CS high");

        // ID: 4-byte burst from 0x00 reads ASCII "ICEP"
        spi_begin;
        spi_byte(8'h80, d);
        check(d == 8'h00, "MISO not 0 during command byte");
        check(miso_pin !== 1'bz, "MISO Hi-Z while CS low");
        spi_byte(8'h00, b0); spi_byte(8'h00, b1); spi_byte(8'h00, b2); spi_byte(8'h00, b3);
        spi_end;
        check({b0, b1, b2, b3} == "ICEP", "ID is not ICEP");
        $display("ID = %s", {b0, b1, b2, b3});
        check(miso_pin === 1'bz, "MISO not Hi-Z after transaction");

        rd16(7'h02, v); check(v == 16'h0202, "VERSION != 0x0202");
        rd16(7'h04, v); check(v[4] == 1'b1, "STATUS.CLK_INTERNAL != 1");
        rd16(7'h0F, v); check(v == 16'hB1D0, "BUILD_ID");
        rd16(7'h05, v); check(v == 16'h0000, "CONTROL reset");
        rd16(7'h06, v); check(v == 16'h0001, "LEDS reset");
        rd16(7'h40, v); check(v == 16'h0000, "reserved reads non-zero");

        // CLK_CNT: two snapshots 100 us apart count 4800 clocks (+-2 for the
        // CS synchroniser and the random start phase)
        @(posedge clk); #1;
        t0 = $realtime; rd_clk(c0);
        #(100000 - ($realtime - t0));
        t1 = $realtime; rd_clk(c1);
        cyc = (t1 - t0) / 20.83333;
        $display("CLK_CNT %0d -> %0d: %0d clocks in %0.1f ns (%0.1f expected)", c0, c1, c1 - c0, t1 - t0, cyc);
        check((c1 - c0) >= 4798 && (c1 - c0) <= 4802, "CLK_CNT delta");
        check(c0 != 32'd0, "CLK_CNT not running");
        // FPGA_IRQ reference = clock counter bit 22
        check(clk_ref === dut.clk_cnt[22], "clk_ref != clk_cnt[22]");
        force dut.clk_cnt = 32'h003F_FFFE;
        @(posedge clk); release dut.clk_cnt;
        repeat (3) @(posedge clk);
        check(clk_ref === 1'b1, "clk_ref does not toggle at bit 22");

        // scratch at random SCK/clock phases (first data word = tightest path)
        for (i = 0; i < 40; i = i + 1) begin
            w = $urandom;
            wr16(7'h03, w);
            rd16(7'h03, v);
            check(v == w, "SCRATCH read-back");
        end

        // burst write CH1..CH16, then burst read back
        spi_begin;
        spi_byte(8'h10, d);
        for (i = 0; i < 16; i = i + 1) begin
            w = 16'd1000 + i * 61;
            spi_byte(w[7:0], d); spi_byte(w[15:8], d);
        end
        spi_end;
        spi_begin;
        spi_byte(8'h90, d);
        for (i = 0; i < 16; i = i + 1) begin
            spi_byte(8'h00, v[7:0]); spi_byte(8'h00, v[15:8]);
            check(v == 16'd1000 + i * 61, "CH burst read-back");
        end
        spi_end;

        // a trailing half register is discarded
        wr16(7'h03, 16'h1234);
        spi_begin;
        spi_byte(8'h03, d); spi_byte(8'hAA, d);       // low byte only
        spi_end;
        rd16(7'h03, v); check(v == 16'h1234, "half-register write was not discarded");

        // writes to read-only registers are ignored
        wr16(7'h00, 16'hFFFF);
        rd16(7'h00, v); check(v == 16'h4349, "ID_LO overwritten");

        // slower clock (1 MHz) works too
        spi_half = 500.0;
        wr16(7'h03, 16'hC0DE);
        rd16(7'h03, v); check(v == 16'hC0DE, "SCRATCH at 1 MHz");

        finish;
    end
endmodule
