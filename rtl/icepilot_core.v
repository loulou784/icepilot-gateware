// IcePilot rev A gateware core, protocol 2.1: 16 x 50 Hz PWM, PPM decoder,
// safety button, LEDs, buzzer, clock counter. Register map: docs/spi-protocol.md.
// Technology-independent; the top level adds the PLL, I/O and RGB driver.
`default_nettype none

module icepilot_core #(
    parameter [15:0] BUILD_ID = 16'h0000,
    parameter        WDT_MS   = 100,       // watchdog timeout
    parameter        FRAME_US = 20000,     // PWM frame (50 Hz)
    parameter        CLK_INTERNAL = 1'b1   // 1 = SB_HFOSC, 0 = 12 MHz pad + PLL (STATUS bit 4)
) (
    input  wire        clk,                // 48 MHz
    input  wire        rst,

    input  wire        spi_sck,
    input  wire        spi_mosi,
    input  wire        spi_cs_n,
    output wire        spi_miso,           // data only; the top tri-states it when CS is high

    output reg         servo_oe,
    output reg  [15:0] ch_out,

    input  wire        rcin_pin,
    input  wire        safety_pin,
    output wire        safety_led,
    output reg         buzzer,
    output wire [2:0]  rgb_on,             // {b, g, r}
    output wire        clk_ref             // clk / 2^23 (5.72 Hz at 48 MHz), for FPGA_IRQ
);
    localparam [15:0] VERSION = 16'h0201;

    // =================================================================
    // Clock counter: free-running count of core clock cycles. It is copied
    // into clk_snap when CS falls, so CLK_CNT_LO/HI read in one transaction
    // are one consistent 32-bit value, taken at the start of the transaction.
    // The Pi compares two snapshots with its own clock to measure the core
    // clock (the internal oscillator is only good to a few percent).
    reg [31:0] clk_cnt  = 32'd0;
    reg [31:0] clk_snap = 32'd0;
    reg [2:0]  cs_c     = 3'b111;
    always @(posedge clk) begin
        clk_cnt <= clk_cnt + 32'd1;
        cs_c    <= {cs_c[1:0], spi_cs_n};
        if (cs_c[2] & ~cs_c[1])
            clk_snap <= clk_cnt;
    end
    assign clk_ref = clk_cnt[22];

    // =================================================================
    // Time base: 1 MHz and 1 kHz strobes
    reg [5:0] us_div;
    reg [9:0] ms_div;
    reg       us_tick, ms_tick;
    always @(posedge clk) begin
        us_tick <= 1'b0;
        ms_tick <= 1'b0;
        if (rst) begin
            us_div <= 6'd0;
            ms_div <= 10'd0;
        end else if (us_div == 6'd47) begin
            us_div  <= 6'd0;
            us_tick <= 1'b1;
            if (ms_div == 10'd999) begin
                ms_div  <= 10'd0;
                ms_tick <= 1'b1;
            end else
                ms_div <= ms_div + 10'd1;
        end else
            us_div <= us_div + 6'd1;
    end

    // =================================================================
    // SPI slave
    wire        fetch, load, wr_en;
    wire [6:0]  fetch_addr, addr, wr_addr;
    wire [5:0]  fetch_base;
    wire [15:0] wr_data;
    reg  [15:0] rd_q;

    spi_slave u_spi (
        .clk(clk), .rst(rst),
        .sck_i(spi_sck), .mosi_i(spi_mosi), .cs_n_i(spi_cs_n), .miso_o(spi_miso),
        .fetch(fetch), .fetch_addr(fetch_addr), .fetch_base(fetch_base), .addr(addr), .rd_word(rd_q),
        .load(load),
        .wr_en(wr_en), .wr_addr(wr_addr), .wr_data(wr_data), .err()
    );

    // =================================================================
    // Registers
    reg [15:0]      scratch;
    reg             out_en;
    reg [3:0]       leds;
    reg [15:0]      buz_period;
    reg [16*16-1:0] ch_val;        // channel n at [n*16 +: 16]

    wire wr_ch = wr_en && (wr_addr[6:4] == 3'h1);

    integer k, kp;
    always @(posedge clk) begin
        if (rst) begin
            scratch    <= 16'h0000;
            out_en     <= 1'b0;
            leds       <= 4'b0001;
            buz_period <= 16'd0;
            ch_val     <= {16*16{1'b0}};
        end else if (wr_en) begin
            case (wr_addr)
                7'h03: scratch    <= wr_data;
                7'h05: out_en     <= wr_data[0];
                7'h06: leds       <= wr_data[3:0];
                7'h07: buz_period <= wr_data;
                default: ;
            endcase
            for (k = 0; k < 16; k = k + 1)
                if (wr_addr == 7'h10 + k) ch_val[k*16 +: 16] <= wr_data;
        end
    end

    // =================================================================
    // Watchdog: armed by the first CH write, trips after WDT_MS ms without one
    reg        written, wdt_tripped;
    reg [7:0]  wdt_ms;
    always @(posedge clk) begin
        if (rst) begin
            written     <= 1'b0;
            wdt_tripped <= 1'b0;
            wdt_ms      <= 8'd0;
        end else if (wr_ch) begin
            written     <= 1'b1;
            wdt_tripped <= 1'b0;
            wdt_ms      <= 8'd0;
        end else if (ms_tick && written) begin
            if (wdt_ms == WDT_MS) wdt_tripped <= 1'b1;
            else                  wdt_ms <= wdt_ms + 8'd1;
        end
    end

    always @(posedge clk)
        servo_oe <= ~rst & out_en & written;

    // =================================================================
    // PWM: one shared microsecond frame counter, all pulses start together.
    // frame_us only changes on us_tick, so the frame-end flag and the
    // per-channel "pulse done" compares are registered a cycle ahead of the
    // next tick.
    reg [14:0] frame_us;           // us elapsed in the frame, minus one
    reg [15:0] fp1;                // frame_us + 1 = us elapsed after the next tick
    reg        last_us;            // frame_us == FRAME_US-1
    wire       frame_start = us_tick & last_us;
    always @(posedge clk) begin
        if (rst) begin
            frame_us <= 15'd0;
            fp1      <= 16'd1;
        end else if (us_tick) begin
            frame_us <= last_us ? 15'd0 : frame_us + 15'd1;
            fp1      <= last_us ? 16'd1 : fp1 + 16'd1;
        end
        last_us <= (frame_us == FRAME_US - 1);
    end

    genvar g;
    generate
        for (g = 0; g < 16; g = g + 1) begin : ch
            wire [15:0] v = ch_val[g*16 +: 16];
            reg         done;
            always @(posedge clk) begin
                done <= (fp1 >= v);
                if (rst || wdt_tripped)
                    ch_out[g] <= 1'b0;
                else if (frame_start)
                    ch_out[g] <= (v != 16'd0);
                else if (us_tick && done)
                    ch_out[g] <= 1'b0;   // after v microseconds
            end
        end
    endgenerate

    // =================================================================
    // PPM decoder: intervals between rising edges
    reg  [2:0]  rs;
    reg  [5:0]  pdiv;
    reg  [11:0] pus;               // us since the last rising edge (saturates at 4095)
    reg  [4:0]  pidx;              // next channel; 30 = frame committed, 31 = frame bad
    reg  [4:0]  rc_count;
    reg  [7:0]  rc_frames;
    reg  [16*12-1:0] rc_ch;        // channel n at [n*12 +: 12]
    wire        rise = rs[1] & ~rs[2];
    // Interval classification, registered (pus changes once per us).
    reg         p_sync, p_chan, p_good, p_room, p_gap;
    always @(posedge clk) begin
        p_sync <= (pus >= 12'd2700);
        p_gap  <= (pus == 12'd2700);
        p_chan <= (pus >= 12'd700) && (pus <= 12'd2300);
        p_good <= (pidx >= 5'd4) && (pidx <= 5'd16);
        p_room <= (pidx < 5'd16);
    end

    // On a rising edge the decision and the interval are registered; the
    // channel registers are written one clock later.
    reg         rise_d, a_sync, a_store;
    reg  [11:0] pus_cap;
    always @(posedge clk) begin
        rs     <= {rs[1:0], rcin_pin};
        rise_d <= rise;
        if (rst) begin
            pdiv      <= 6'd0;
            pus       <= 12'hFFF;
            pidx      <= 5'd31;
            rc_count  <= 5'd0;
            rc_frames <= 8'd0;
            rc_ch     <= {16*12{1'b0}};
            rise_d    <= 1'b0;
        end else if (rise) begin
            pdiv    <= 6'd0;
            pus     <= 12'd0;
            pus_cap <= pus;
            a_sync  <= p_sync;
            a_store <= ~p_sync & p_chan & p_room;
        end else begin
            pdiv <= (pdiv == 6'd47) ? 6'd0 : pdiv + 6'd1;
            if (pdiv == 6'd47 && pus != 12'hFFF) pus <= pus + 12'd1;
            if (rise_d) begin
                if (a_sync)                              // end of the sync gap
                    pidx <= 5'd0;
                else if (a_store) begin
                    for (kp = 0; kp < 16; kp = kp + 1)
                        if (pidx == kp) rc_ch[kp*12 +: 12] <= pus_cap;
                    pidx <= pidx + 5'd1;
                end else
                    pidx <= 5'd31;                       // bad interval
            end else if (p_gap && p_good && pidx != 5'd30) begin
                // 2700 us without a rising edge: the frame is complete, publish it
                rc_count  <= pidx;
                rc_frames <= rc_frames + 8'd1;
                pidx      <= 5'd30;
            end
        end
    end

    // =================================================================
    // Safety button: 1 ms sampling, 16 equal samples to change
    reg [1:0] ss;
    reg [3:0] db;
    reg       safety_sw;
    always @(posedge clk) begin
        ss <= {ss[0], safety_pin};
        if (rst) begin
            safety_sw <= 1'b0;
            db        <= 4'd0;
        end else if (ms_tick) begin
            if (ss[1] != safety_sw) begin
                db <= db + 4'd1;
                if (db == 4'd15) begin
                    safety_sw <= ss[1];
                    db        <= 4'd0;
                end
            end else
                db <= 4'd0;
        end
    end

    // =================================================================
    // LEDs and buzzer
    assign safety_led = leds[0];
    assign rgb_on     = leds[3:1];

    reg [13:0] bc;
    wire       bvalid = (buz_period >= 16'd50) && (buz_period <= 16'd10000);
    always @(posedge clk) begin
        if (rst || !bvalid) begin
            bc     <= 14'd0;
            buzzer <= 1'b0;
        end else begin
            if (us_tick)
                bc <= ({2'b00, bc} >= buz_period - 16'd1) ? 14'd0 : bc + 14'd1;
            buzzer <= ({2'b00, bc} < {1'b0, buz_period[15:1]});
        end
    end

    // =================================================================
    // Read path. rd_q is captured by the SPI shift register at the end of the
    // cycle after the fetch edge.
    wire [15:0] status = {11'd0, CLK_INTERNAL, written, servo_oe, wdt_tripped, safety_sw};
    // Readable registers 0x00..0x3F as one flat vector (0x40..0x7F read 0).
    wire [64*16-1:0] rf;
    genvar ri;
    generate
        for (ri = 0; ri < 64; ri = ri + 1) begin : rfm
            if (ri == 7'h00)                    assign rf[ri*16 +: 16] = 16'h4349;
            else if (ri == 7'h01)               assign rf[ri*16 +: 16] = 16'h5045;
            else if (ri == 7'h02)               assign rf[ri*16 +: 16] = VERSION;
            else if (ri == 7'h03)               assign rf[ri*16 +: 16] = scratch;
            else if (ri == 7'h04)               assign rf[ri*16 +: 16] = status;
            else if (ri == 7'h05)               assign rf[ri*16 +: 16] = {15'd0, out_en};
            else if (ri == 7'h06)               assign rf[ri*16 +: 16] = {12'd0, leds};
            else if (ri == 7'h07)               assign rf[ri*16 +: 16] = buz_period;
            else if (ri == 7'h08)               assign rf[ri*16 +: 16] = clk_snap[15:0];
            else if (ri == 7'h09)               assign rf[ri*16 +: 16] = clk_snap[31:16];
            else if (ri == 7'h0F)               assign rf[ri*16 +: 16] = BUILD_ID;
            else if (ri >= 7'h10 && ri <= 7'h1F) assign rf[ri*16 +: 16] = ch_val[(ri-16)*16 +: 16];
            else if (ri == 7'h20)               assign rf[ri*16 +: 16] = {rc_frames, 3'd0, rc_count};
            else if (ri >= 7'h21 && ri <= 7'h30) assign rf[ri*16 +: 16] = {4'd0, rc_ch[(ri-33)*12 +: 12]};
            else                                assign rf[ri*16 +: 16] = 16'h0000;
        end
    endgenerate

    // The upper 6 address bits are known >= 6 clocks before the fetch, so
    // the read mux is pipelined over 3 clocks: register the base, mux within
    // each group of 16 registers (0x00, 0x10, 0x20, 0x30), select the group.
    // Both candidates (address LSB 0 and 1) are kept and the last address bit
    // picks one on the fetch edge.
    reg [5:0]  base_r;
    reg [1:0]  grp_r;
    reg        hi_r;               // base >= 0x40 (0x40..0x7F read 0)
    reg [4*16-1:0] ge, go;        // group gq at [gq*16 +: 16]
    reg [15:0]     rd_even, rd_odd;
    genvar gq, gj;
    generate
        for (gq = 0; gq < 4; gq = gq + 1) begin : grp
            wire [8*16-1:0] ev, od;    // the group's even / odd registers
            for (gj = 0; gj < 8; gj = gj + 1) begin : wrd
                assign ev[gj*16 +: 16] = rf[(gq*16 + gj*2)     * 16 +: 16];
                assign od[gj*16 +: 16] = rf[(gq*16 + gj*2 + 1) * 16 +: 16];
            end
            always @(posedge clk) begin
                ge[gq*16 +: 16] <= ev[base_r[2:0]*16 +: 16];
                go[gq*16 +: 16] <= od[base_r[2:0]*16 +: 16];
            end
        end
    endgenerate
    always @(posedge clk) begin
        base_r <= fetch_base;
        grp_r  <= base_r[4:3];
        hi_r   <= base_r[5];
        rd_even <= hi_r ? 16'h0000 : ge[grp_r*16 +: 16];
        rd_odd  <= hi_r ? 16'h0000 : go[grp_r*16 +: 16];
        if (fetch) rd_q <= fetch_addr[0] ? rd_odd : rd_even;
    end
endmodule

`default_nettype wire
