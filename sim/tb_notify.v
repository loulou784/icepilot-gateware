`timescale 1ns/1fs
// Safety button debounce, LED/RGB write, buzzer tone and silencing.
module tb_notify;
`include "tb_common.vh"

    reg [15:0] v;
    realtime   r0, r1, f0;
    integer    i;

    initial begin
        reset_dut;
        check(rgb == 3'b000, "RGB reset state");

        // button with 3 ms of contact bounce, then held
        for (i = 0; i < 6; i = i + 1) begin sw = ~sw; #500_000; end
        sw = 1'b1;
        #10_000_000;
        rd16(7'h04, v); check(v[0] == 1'b0, "button reported before 16 ms stable");
        #10_000_000;
        rd16(7'h04, v); check(v[0] == 1'b1, "button press not reported");
        sw = 1'b0; #5_000_000; sw = 1'b1; #5_000_000;    // 5 ms glitch: ignored
        rd16(7'h04, v); check(v[0] == 1'b1, "5 ms release glitch not filtered");
        sw = 1'b0; #20_000_000;
        rd16(7'h04, v); check(v[0] == 1'b0, "button release not reported");

        // LEDs: LEDS drives the safety LED once channel values arrive
        wr16(7'h10, 16'd1500);
        #2_000;
        wr16(7'h06, 16'h000E);
        check(led == 1'b0 && rgb == 3'b111, "LEDS = 0x0E");
        wr16(7'h06, 16'h0003);
        check(led == 1'b1 && rgb == 3'b001, "LEDS = 0x03 (safety + red)");
        rd16(7'h06, v); check(v == 16'h0003, "LEDS read-back");

        // buzzer: 250 us period (4 kHz), 50 % duty
        check(buz == 1'b0, "buzzer not silent at reset");
        wr16(7'h07, 16'd250);
        @(posedge buz); r0 = $realtime;
        @(negedge buz); f0 = $realtime;
        @(posedge buz); r1 = $realtime;
        $display("buzzer period %0.3f us, high %0.3f us", (r1 - r0) / 1000.0, (f0 - r0) / 1000.0);
        check((r1 - r0) > 249_990 && (r1 - r0) < 250_010, "buzzer period != 250 us");
        check((f0 - r0) > 124_990 && (f0 - r0) < 125_010, "buzzer high != 125 us");

        wr16(7'h07, 16'd0);
        #300_000; check(buz == 1'b0, "buzzer not silent with period 0");
        wr16(7'h07, 16'd20000);                           // out of range
        #300_000; check(buz == 1'b0, "buzzer not silent with period 20000");
        wr16(7'h07, 16'd30);                              // out of range
        #300_000; check(buz == 1'b0, "buzzer not silent with period 30");

        finish;
    end
endmodule
