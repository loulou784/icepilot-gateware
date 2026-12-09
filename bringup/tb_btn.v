`timescale 1ns/1ps
module SB_HFOSC #(parameter CLKHF_DIV="0b00") (input CLKHFPU, input CLKHFEN, output reg CLKHF);
  initial CLKHF = 0; always #83.333 CLKHF = ~CLKHF;   // 6 MHz
endmodule
module SB_LED_DRV_CUR (input EN, output LEDPU); assign LEDPU = EN; endmodule
module SB_RGB_DRV #(parameter CURRENT_MODE="", RGB0_CURRENT="", RGB1_CURRENT="", RGB2_CURRENT="")
  (input RGBLEDEN, RGB0PWM, RGB1PWM, RGB2PWM, RGBPU, output RGB0, RGB1, RGB2);
  assign RGB0 = ~RGB0PWM; assign RGB1 = ~RGB1PWM; assign RGB2 = ~RGB2PWM;
endmodule
module tb;
  reg sw = 0; wire irq, oe, led, bz, r, g, b;
  icepilot_button_rgb_test dut(.clk12(1'b0), .spi_sck(1'b0), .spi_mosi(1'b0), .spi_cs_n(1'b1),
    .fpga_irq(irq), .servo_oe(oe), .safety_sw(sw), .safety_led(led), .buzzer(bz), .rgb0(r), .rgb1(g), .rgb2(b));
  integer edges = 0, slot = 0; time t0;
  always @(posedge bz) edges = edges + 1;
  initial begin
    for (slot = 0; slot < 8; slot = slot + 1) begin
      edges = 0; #150_000_000;
      $display("slot %0d (%0d-%0d ms): %0d buzzer rising edges -> %0d Hz avg over 150 ms, buzzer now %b", slot, slot*150, slot*150+150, edges, edges*1000/150, bz);
    end
    sw = 1; #1000; $display("button pressed: led=%b irq=%b", led, irq);
    for (slot = 0; slot < 3; slot = slot + 1) begin
      edges = 0; #500_000_000; $display("held step %0d: %0d Hz", slot, edges*2);
    end
    sw = 0; #1000; $display("button released: led=%b irq=%b buzzer=%b", led, irq, bz);
    edges = 0; #100_000_000; $display("100 ms after release (expect 0): %0d buzzer edges, servo_oe=%b", edges, oe);
    $finish;
  end
endmodule
