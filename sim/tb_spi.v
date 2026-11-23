`timescale 1ns/1fs
// SPI framing: ID burst, VERSION, scratch R/W at random phases, burst write
// and read-back of CH1..16, MISO tri-state, reserved reads, half-register writes.
module tb_spi;
`include "tb_common.vh"

    reg [15:0] v, w;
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

        rd16(7'h02, v); check(v == 16'h0200, "VERSION != 0x0200");
        rd16(7'h0F, v); check(v == 16'hB1D0, "BUILD_ID");
        rd16(7'h05, v); check(v == 16'h0000, "CONTROL reset");
        rd16(7'h06, v); check(v == 16'h0001, "LEDS reset");
        rd16(7'h40, v); check(v == 16'h0000, "reserved reads non-zero");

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
