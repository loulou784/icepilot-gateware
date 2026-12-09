`default_nettype none
module diag_C (
    input wire clk12, input wire spi_sck, input wire spi_mosi, output wire spi_miso, input wire spi_cs_n,
    output wire fpga_irq, output wire servo_oe, input wire [15:0] servo_ch, input wire rcin,
    input wire safety_sw, output wire safety_led, output wire buzzer);
    assign fpga_irq = clk12;
    assign servo_oe = 1'b0; assign buzzer = 1'b0; assign safety_led = 1'b1;
    SB_IO #(.PIN_TYPE(6'b1010_01), .PULLUP(1'b0)) u_miso (.PACKAGE_PIN(spi_miso), .OUTPUT_ENABLE(~spi_cs_n), .D_OUT_0(spi_mosi));
endmodule
