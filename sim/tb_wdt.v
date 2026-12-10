`timescale 1ns/1fs
// Watchdog: 100 ms after the last CH write all pulses stop, STATUS shows it,
// SERVO_OE drops, the next CH write resumes both.
module tb_wdt;
`include "tb_common.vh"

    reg [15:0] v;
    realtime   t_last, t_trip;
    integer    pulses;

    always @(posedge ch[0]) pulses = pulses + 1;

    initial begin
        pulses = 0;
        reset_dut;
        rd16(7'h04, v); check(v[1] == 1'b0, "WDT tripped before any write");

        wr16(7'h10, 16'd1500);
        t_last = $realtime;
        wr16(7'h05, 16'h0001);
        rd16(7'h04, v); check(v[3:1] == 3'b110, "STATUS after write (written, OE, not tripped)");

        // stop writing: wait for the trip
        wait (dut.wdt_tripped == 1'b1);
        t_trip = $realtime;
        $display("tripped %0.3f ms after the last CH write", (t_trip - t_last) / 1e6);
        check((t_trip - t_last) >= 100e6 && (t_trip - t_last) <= 101.1e6, "trip time not 100..101 ms");
        rd16(7'h04, v);
        check(v[1] == 1'b1, "STATUS.WDT_TRIPPED not set");
        check(v[2] == 1'b0, "SERVO_OE not dropped on trip");
        check(servo_oe == 1'b0, "SERVO_OE pin not low on trip");

        // no pulses while tripped
        pulses = 0;
        #25_000_000;
        check(pulses == 0, "pulses while tripped");
        check(ch == 16'd0, "outputs not low while tripped");

        // a CH write resumes output
        wr16(7'h10, 16'd1500);
        rd16(7'h04, v); check(v[1] == 1'b0, "trip not cleared by CH write");
        check(v[2] == 1'b1 && servo_oe == 1'b1, "SERVO_OE not back after CH write");
        #25_000_000;
        check(pulses >= 1, "pulses did not resume");

        finish;
    end
endmodule
