// IcePilot rev A FPGA test bitstream (no external clock needed).
//   - clock: internal HFOSC 48 MHz / 8 = 6 MHz (the 12 MHz oscillator on pin 35 is dead)
//   - RGB LED cycles red -> green -> blue, 1 s each, lowest current step
//   - safety LED (pin 32) = safety button (pin 36, active-high, 10k pull-down on board)
//   - FPGA_IRQ (pin 19 -> Pi GPIO25) = safety button, so the Pi can read it
//   - buzzer (pin 37) plays a short C7-E7-G7-C8 tune at power-on (0.75 s); afterwards,
//     holding the button beeps 1 -> 2 -> 4 kHz (0.5 s each); the buzzer is low otherwise
//   - SERVO_OE driven low; servo channels, RCIN and MISO stay Hi-Z
// Same port names as icepilot_top, so constraints/icepilot-rev-a.pcf applies.
`default_nettype none

module icepilot_button_rgb_test (
    input  wire clk12,        // unused (oscillator dead)
    input  wire spi_sck,
    input  wire spi_mosi,
    input  wire spi_cs_n,
    output wire fpga_irq,
    output wire servo_oe,
    input  wire safety_sw,
    output wire safety_led,
    output wire buzzer,
    output wire rgb0,         // red
    output wire rgb1,         // green
    output wire rgb2          // blue
);
    wire clk;
    SB_HFOSC #(.CLKHF_DIV("0b11")) u_osc (.CLKHFPU(1'b1), .CLKHFEN(1'b1), .CLKHF(clk));

    // RGB sequencer: 6 000 000 cycles = 1 s per colour
    reg [22:0] div = 23'd0;
    reg [1:0]  col = 2'd0;
    always @(posedge clk) begin
        if (div == 23'd5_999_999) begin
            div <= 23'd0;
            col <= (col == 2'd2) ? 2'd0 : col + 2'd1;
        end else
            div <= div + 23'd1;
    end

    // button: two-flop synchroniser, no debounce (the LED follows the raw button)
    reg [1:0] sw_s = 2'b00;
    always @(posedge clk) sw_s <= {sw_s[0], safety_sw};

    // power-on tune: C7 E7 G7 C8 (C8 held twice as long), 50 % square wave.
    // Each 150 ms slot = 120 ms tone + 30 ms gap. The buzzer stays low afterwards
    // (5 V magnetic buzzer: never leave it high).
    localparam SLOT = 20'd899_999, TONE = 20'd720_000;
    reg  [19:0] t    = 20'd0;    // time inside the slot
    reg  [2:0]  note = 3'd0;     // slot index; 5 = tune finished
    wire playing = (note != 3'd5);
    wire held    = (note == 3'd3);   // no gap between the two C8 slots
    always @(posedge clk)
        if (playing) begin
            if (t == SLOT) begin t <= 20'd0; note <= note + 3'd1; end
            else t <= t + 20'd1;
        end

    // after the tune: while the button is held, beep 1 kHz -> 2 kHz -> 4 kHz, 0.5 s each
    reg  [21:0] st   = 22'd0;
    reg  [1:0]  step = 2'd0;
    always @(posedge clk)
        if (playing || !sw_s[1]) begin st <= 22'd0; step <= 2'd0; end
        else if (st == 22'd2_999_999) begin st <= 22'd0; step <= (step == 2'd2) ? 2'd0 : step + 2'd1; end
        else st <= st + 22'd1;

    reg [11:0] half;             // half period in 6 MHz cycles = 3e6 / f
    always @(*) begin
        if (playing)
            case (note)
                3'd0:    half = 12'd1433;   // C7 2093 Hz
                3'd1:    half = 12'd1138;   // E7 2637 Hz
                3'd2:    half = 12'd957;    // G7 3136 Hz
                default: half = 12'd717;    // C8 4186 Hz
            endcase
        else
            case (step)
                2'd0:    half = 12'd3000;   // 1 kHz
                2'd1:    half = 12'd1500;   // 2 kHz
                default: half = 12'd750;    // 4 kHz
            endcase
    end

    wire tone_on = playing ? (held || t < TONE) : sw_s[1];
    reg  [11:0] ph = 12'd0;
    reg         sq = 1'b0;
    always @(posedge clk)
        if (!tone_on) begin ph <= 12'd0; sq <= 1'b0; end
        else if (ph >= half - 12'd1) begin ph <= 12'd0; sq <= ~sq; end
        else ph <= ph + 12'd1;

    assign safety_led = sw_s[1];
    assign fpga_irq   = sw_s[1];
    assign servo_oe   = 1'b0;
    assign buzzer     = tone_on & sq;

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
