`timescale 1ns/1fs
// PWM timing: 50 Hz frame, pulse widths in us, zero = no pulse, all channels
// start together, SERVO_OE gating.
module tb_pwm;
`include "tb_common.vh"

    reg [15:0] v;
    reg [7:0]  d;
    integer i;
    realtime r0, f0, r1, f1, r15, f15, r0b;
    integer  ch2_edges;

    always @(posedge ch[2]) ch2_edges = ch2_edges + 1;

    initial begin
        ch2_edges = 0;
        reset_dut;

        wr16(7'h05, 16'h0001);                         // OUT_EN before any value
        repeat (10) @(posedge clk);
        check(servo_oe == 1'b0, "SERVO_OE high before any CH write");

        // CH1 = 1500, CH2 = 1000, CH3 = 0, CH4..15 = 1200, CH16 = 2000
        spi_begin;
        spi_byte(8'h10, d);
        for (i = 0; i < 16; i = i + 1) begin
            v = (i == 0) ? 16'd1500 : (i == 1) ? 16'd1000 : (i == 2) ? 16'd0 :
                (i == 15) ? 16'd2000 : 16'd1200;
            spi_byte(v[7:0], d); spi_byte(v[15:8], d);
        end
        spi_end;
        repeat (10) @(posedge clk);
        check(servo_oe == 1'b1, "SERVO_OE low after CH write + OUT_EN");

        // keep the watchdog fed in the background
        fork
            begin : feed
                forever begin
                    #10_000_000;
                    wr16(7'h12, 16'd0);                // CH3 = 0 again
                end
            end
            begin
                @(posedge ch[0]); r0 = $realtime;
                @(negedge ch[0]); f0 = $realtime;
                @(posedge ch[0]); r0b = $realtime;
                disable feed;
            end
            begin
                @(posedge ch[1]); r1 = $realtime;
                @(negedge ch[1]); f1 = $realtime;
            end
            begin
                @(posedge ch[15]); r15 = $realtime;
                @(negedge ch[15]); f15 = $realtime;
            end
        join

        $display("CH1 %0.3f us, CH2 %0.3f us, CH16 %0.3f us, period %0.3f us",
                 (f0 - r0) / 1000.0, (f1 - r1) / 1000.0, (f15 - r15) / 1000.0, (r0b - r0) / 1000.0);
        check((f0 - r0)  > 1499_990 && (f0 - r0)  < 1500_010, "CH1 width != 1500 us");
        check((f1 - r1)  >  999_990 && (f1 - r1)  < 1000_010, "CH2 width != 1000 us");
        check((f15 - r15) > 1999_990 && (f15 - r15) < 2000_010, "CH16 width != 2000 us");
        check((r0b - r0) > 19_999_990 && (r0b - r0) < 20_000_010, "period != 20000 us");
        check(r0 == r1 && r0 == r15, "channels do not start together");
        check(ch2_edges == 0, "CH3 (value 0) pulsed");

        // OUT_EN = 0 drops SERVO_OE
        wr16(7'h05, 16'h0000);
        repeat (10) @(posedge clk);
        check(servo_oe == 1'b0, "SERVO_OE still high after OUT_EN = 0");

        finish;
    end
endmodule
