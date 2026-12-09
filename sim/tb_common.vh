// Shared testbench harness: 48 MHz clock, DUT (icepilot_core), SPI master.

reg clk = 1'b0;
always #10.41667 clk = ~clk;          // 48 MHz
reg rst = 1'b1;

reg         sck = 1'b0, mosi = 1'b0, csn = 1'b1;
wire        miso_core;
reg         rcin = 1'b0, sw = 1'b0;
wire        servo_oe, led, buz;
wire [15:0] ch;
wire [2:0]  rgb;
wire        clk_ref;

icepilot_core #(.BUILD_ID(16'hB1D0)) dut (
    .clk(clk), .rst(rst),
    .spi_sck(sck), .spi_mosi(mosi), .spi_cs_n(csn), .spi_miso(miso_core),
    .servo_oe(servo_oe), .ch_out(ch),
    .rcin_pin(rcin), .safety_pin(sw), .safety_led(led), .buzzer(buz), .rgb_on(rgb),
    .clk_ref(clk_ref)
);

// Pin model: tri-state while CS is high, 8 ns pad + 100 ohm trace delay.
wire miso_pin;
assign #8 miso_pin = csn ? 1'bz : miso_core;

integer errors = 0;
task check(input cond, input [8*80-1:0] msg);
    begin
        if (!cond) begin
            errors = errors + 1;
            $display("FAIL: %0s (t=%0t)", msg, $time);
        end
    end
endtask

task finish;
    begin
        if (errors == 0) $display("PASS");
        else             $display("FAIL: %0d error(s)", errors);
        $finish;
    end
endtask

// ---------------- SPI master, mode 0 ----------------
real spi_half = 62.5;                  // 8 MHz
real setup_ns = 5.0;                   // master samples MISO 5 ns before SCK rises

task spi_byte(input [7:0] tx, output [7:0] rx);
    integer b;
    begin
        for (b = 7; b >= 0; b = b - 1) begin
            mosi = tx[b];
            #(spi_half - setup_ns);
            rx[b] = miso_pin;
            #(setup_ns);
            sck = 1'b1;
            #(spi_half);
            sck = 1'b0;
        end
    end
endtask

task spi_begin;
    begin
        #($urandom % 21);              // random phase against the 48 MHz clock
        csn = 1'b0;
        #60;
    end
endtask

task spi_end;
    begin
        #60;
        csn = 1'b1;
        #150;
    end
endtask

task wr16(input [6:0] a, input [15:0] v);
    reg [7:0] d;
    begin
        spi_begin;
        spi_byte({1'b0, a}, d);
        spi_byte(v[7:0], d);
        spi_byte(v[15:8], d);
        spi_end;
    end
endtask

task rd16(input [6:0] a, output [15:0] v);
    reg [7:0] d;
    begin
        spi_begin;
        spi_byte({1'b1, a}, d);
        spi_byte(8'h00, v[7:0]);
        spi_byte(8'h00, v[15:8]);
        spi_end;
    end
endtask

// CLK_CNT_LO/HI in one transaction: the snapshot taken when CS fell
task rd_clk(output [31:0] c);
    reg [7:0] d;
    begin
        spi_begin;
        spi_byte(8'h88, d);
        spi_byte(8'h00, c[7:0]);
        spi_byte(8'h00, c[15:8]);
        spi_byte(8'h00, c[23:16]);
        spi_byte(8'h00, c[31:24]);
        spi_end;
    end
endtask

task reset_dut;
    begin
        rst = 1'b1;
        repeat (10) @(posedge clk);
        rst = 1'b0;
        repeat (10) @(posedge clk);
    end
endtask
