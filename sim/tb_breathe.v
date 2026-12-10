`timescale 1ns/1fs
// Safety LED breathes with no commands (before the first CH write and after a
// watchdog trip) and follows LEDS bit 0 while CH writes arrive. With no
// commands the RGB LED is off and the buzzer silent, whatever LEDS and BUZZER say.
// BREATHE_MS = 1 here, so one fade each way takes 255 ms.
module tb_breathe;
`include "tb_common.vh"
    defparam dut.BREATHE_MS = 1;

    integer i, hi, toggles;
    reg     prev;

    // fraction of 1 us samples over 1 ms with the LED on, in percent
    task duty(output integer pct);
        begin
            hi = 0; toggles = 0; prev = led;
            for (i = 0; i < 1000; i = i + 1) begin
                #1000;
                if (led) hi = hi + 1;
                if (led != prev) toggles = toggles + 1;
                prev = led;
            end
            pct = hi / 10;
        end
    endtask

    integer d0, d1, d2, d3, d4;
    integer sq_err = 0;
    always @(posedge clk) if (!rst && dut.br_sq != dut.br * dut.br) sq_err = sq_err + 1;
    initial begin
        reset_dut;
        // RGB and buzzer set before any CH write: they stay off
        wr16(7'h06, 16'h000F); wr16(7'h07, 16'd250);
        #1_000_000;
        check(rgb == 3'b000, "RGB on before the first CH write");
        check(buz == 1'b0,   "buzzer sounding before the first CH write");
        // ramp up: dim at the start, ~25 % (64/255 squared ~ 6 %) ... full at 255 ms
        #20_000_000;  duty(d0);                   // br ~ 20  -> ~0.6 %
        #110_000_000; duty(d1);                   // br ~ 130 -> ~26 %
        #120_000_000; duty(d2);                   // br ~ 250 -> ~96 %
        #250_000_000; duty(d3);                   // ramp down, br ~ 5 -> 0 %
        $display("breathing duty %0d%% %0d%% %0d%% %0d%% (toggles in last window %0d)", d0, d1, d2, d3, toggles);
        check(d0 <= 2,               "not dim at the start of the fade-in");
        check(d1 >= 15 && d1 <= 40,  "not half-bright mid fade-in");
        check(d2 >= 90,              "not bright at the top");
        check(d3 <= 2,               "not dark at the bottom");
        check(d1 > d0 && d2 > d1,    "fade-in not increasing");

        // commands: LEDs follow LEDS (0x0F, all on), the buzzer sounds
        wr16(7'h10, 16'd1500);
        #5_000; duty(d4);
        check(d4 == 100, "LED not solid on (LEDS = 1) with commands");
        check(rgb == 3'b111, "RGB not following LEDS with commands");
        check(toggles == 0, "safety LED toggling with commands");
        hi = 0; for (i = 0; i < 1000; i = i + 1) begin #1000; if (buz) hi = hi + 1; end
        check(hi > 400 && hi < 600, "buzzer not sounding with commands");
        wr16(7'h10, 16'd1500); wr16(7'h06, 16'h000E);
        #5_000; duty(d4);
        check(d4 == 0, "LED not off (LEDS bit 0 = 0) with commands");

        // stop writing: after the watchdog trips it breathes again
        wait (dut.wdt_tripped == 1'b1);
        #130_000_000; duty(d4);
        $display("after trip duty %0d%%", d4);
        check(d4 > 0 && d4 < 100, "LED not breathing after the watchdog tripped");
        check(servo_oe == 1'b0, "SERVO_OE high after the watchdog tripped");
        check(rgb == 3'b000, "RGB on after the watchdog tripped");
        check(buz == 1'b0,   "buzzer sounding after the watchdog tripped");
        wr16(7'h10, 16'd1500);
        #5_000;
        check(rgb == 3'b111, "RGB not back after a CH write");

        check(sq_err == 0, "incremental square != br * br");
        finish;
    end
endmodule
