// Bring-up bitstream (hardware doc §11 step 2): proves CRESET -> CDONE and the
// 12 MHz oscillator. No PLL, no SPI.
//   - safety LED blinks at 1 Hz
//   - RGB cycles red -> green -> blue, 1 s each, at the lowest current step
//   - SERVO_OE, BUZZER and FPGA_IRQ are driven low; channels, MISO and the
//     flash CS stay Hi-Z.
// Same port names as icepilot_top so the same .pcf applies.
`default_nettype none

module blink_top (
    input  wire        clk12,
    input  wire        spi_sck,
    input  wire        spi_mosi,
    input  wire        spi_cs_n,
    output wire        fpga_irq,
    output wire        servo_oe,
    input  wire [15:0] servo_ch,
    input  wire        rcin,
    input  wire        safety_sw,
    output wire        safety_led,
    output wire        buzzer,
    output wire        rgb0,
    output wire        rgb1,
    output wire        rgb2
);
    reg [23:0] div = 24'd0;
    reg [1:0]  col = 2'd0;
    reg        led = 1'b0;
    always @(posedge clk12) begin
        if (div == 24'd5_999_999) begin      // 0.5 s
            div <= 24'd0;
            led <= ~led;
            if (led) col <= (col == 2'd2) ? 2'd0 : col + 2'd1;
        end else
            div <= div + 24'd1;
    end

    assign safety_led = led;
    assign servo_oe   = 1'b0;
    assign buzzer     = 1'b0;
    assign fpga_irq   = 1'b0;

    wire led_pu;
    SB_LED_DRV_CUR u_ledcur (.EN(1'b1), .LEDPU(led_pu));
    SB_RGB_DRV #(
        .CURRENT_MODE("0b0"),
        .RGB0_CURRENT("0b000001"),
        .RGB1_CURRENT("0b000001"),
        .RGB2_CURRENT("0b000001")
    ) u_rgb (
        .RGBLEDEN(1'b1),
        .RGB0PWM(col == 2'd0),
        .RGB1PWM(col == 2'd1),
        .RGB2PWM(col == 2'd2),
        .RGBPU(led_pu),
        .RGB0(rgb0), .RGB1(rgb1), .RGB2(rgb2)
    );
endmodule

`default_nettype wire
