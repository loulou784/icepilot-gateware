`default_nettype none
// PLL diagnostic: FPGA_IRQ (pin 19 -> Pi GPIO25) = pll_lock & clk48/2^23 (~5.72 Hz toggle).
// RGB: green = locked, red = not locked. Everything else as blink (outputs safe).
module pll_diag (
    input wire clk12, input wire spi_sck, input wire spi_mosi, input wire spi_cs_n,
    output wire fpga_irq, output wire servo_oe, input wire [15:0] servo_ch, input wire rcin,
    input wire safety_sw, output wire safety_led, output wire buzzer,
    output wire rgb0, output wire rgb1, output wire rgb2);
    wire clk, lock;
    SB_PLL40_PAD #(.FEEDBACK_PATH("SIMPLE"), .DIVR(4'b0000), .DIVF(7'b0111111), .DIVQ(3'b100), .FILTER_RANGE(3'b001))
        u_pll (.PACKAGEPIN(clk12), .PLLOUTGLOBAL(clk), .LOCK(lock), .RESETB(1'b1), .BYPASS(1'b0));
    reg [22:0] d = 0;
    always @(posedge clk) d <= d + 1;
    assign fpga_irq = lock & d[22];
    assign servo_oe = 1'b0; assign buzzer = 1'b0; assign safety_led = lock;
    wire pu; SB_LED_DRV_CUR c (.EN(1'b1), .LEDPU(pu));
    SB_RGB_DRV #(.CURRENT_MODE("0b0"), .RGB0_CURRENT("0b000001"), .RGB1_CURRENT("0b000001"), .RGB2_CURRENT("0b000001"))
        r (.RGBLEDEN(1'b1), .RGB0PWM(~lock), .RGB1PWM(lock), .RGB2PWM(1'b0), .RGBPU(pu), .RGB0(rgb0), .RGB1(rgb1), .RGB2(rgb2));
endmodule
