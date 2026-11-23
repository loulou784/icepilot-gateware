`timescale 1ns/1fs
// PPM decoder: 8-channel frames (normal and inverted polarity), 16-channel
// frame, bad frame rejection, register read-back.
module tb_ppm;
`include "tb_common.vh"

    reg [15:0] v, st;
    integer    i;
    integer    vals [0:15];

    // One PPM frame: each channel is a 300 us marker pulse followed by a gap,
    // rising edge to rising edge = channel value; then a sync gap.
    task ppm_frame(input integer n, input inv);
        integer c;
        begin
            for (c = 0; c < n; c = c + 1) begin
                rcin = ~inv; #300_000;
                rcin =  inv; #((vals[c] - 300) * 1000);
            end
            rcin = ~inv; #300_000;                     // marker ending the last channel
            rcin =  inv; #(3500 * 1000);               // sync gap
        end
    endtask

    initial begin
        reset_dut;
        rd16(7'h20, v); check(v == 16'h0000, "RCIN_STATUS reset");

        for (i = 0; i < 16; i = i + 1) vals[i] = 1000 + i * 63;

        // 8 channels, normal polarity, 3 frames (the first starts the sync)
        rcin = 1'b0; #(5000 * 1000);
        ppm_frame(8, 1'b0); ppm_frame(8, 1'b0); ppm_frame(8, 1'b0);
        rd16(7'h20, st);
        $display("RCIN_STATUS = %h", st);
        check(st[4:0] == 5'd8, "channel count != 8");
        check(st[15:8] >= 8'd2, "frame counter did not advance");
        for (i = 0; i < 8; i = i + 1) begin
            rd16(7'h21 + i, v);
            check(v >= vals[i] - 1 && v <= vals[i] + 1, "channel value");
        end

        // inverted polarity, new values
        for (i = 0; i < 16; i = i + 1) vals[i] = 2000 - i * 50;
        ppm_frame(8, 1'b1); ppm_frame(8, 1'b1);
        rd16(7'h20, v);
        check(v[4:0] == 5'd8, "inverted: channel count != 8");
        check(v[15:8] != st[15:8], "inverted: frame counter did not advance");
        rd16(7'h21, v); check(v >= 1999 && v <= 2001, "inverted: CH1 value");
        rd16(7'h28, v); check(v >= 1649 && v <= 1651, "inverted: CH8 value");

        // 16 channels (back to normal polarity: idle low first)
        rcin = 1'b0; #(3500 * 1000);
        ppm_frame(16, 1'b0); ppm_frame(16, 1'b0);
        rd16(7'h20, st); check(st[4:0] == 5'd16, "channel count != 16");
        rd16(7'h30, v);  check(v >= vals[15] - 1 && v <= vals[15] + 1, "CH16 value");

        // a frame with an out-of-range interval is not counted
        vals[3] = 2600;
        ppm_frame(16, 1'b0);
        rd16(7'h20, v); check(v[15:8] == st[15:8], "bad frame counted");
        vals[3] = 1500;
        ppm_frame(16, 1'b0);
        rd16(7'h20, v); check(v[15:8] == st[15:8] + 8'd1, "good frame after bad one not counted");

        finish;
    end
endmodule
