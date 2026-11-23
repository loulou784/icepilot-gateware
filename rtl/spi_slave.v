// IcePilot SPI slave (mode 0, oversampled by the 48 MHz core clock).
// Framing: see docs/spi-protocol.md §2 (16-bit registers, auto-increment).
//   byte 0      : R/W (1 = read) + 7-bit register address
//   bytes 1..   : 16-bit registers, little-endian, auto-incrementing
//
// Timing (all relative to the core clock):
//   - SCK/MOSI/CS go through 2-flop synchronisers of equal depth.
//   - `fetch` is a combinational strobe, valid in the cycle before the edge that
//     must start reading register `fetch_addr` (synchronous EBR read). `addr`
//     holds that address one cycle later, when `rd_word` must be valid; `load`
//     is high in that cycle and the word is captured into the shift register
//     at the following edge.
//   - MISO is valid at most 3 core clocks + synchroniser uncertainty after the
//     SCK rising edge that ended the previous word (≈ 83 ns + pad delay).
`default_nettype none

module spi_slave (
    input  wire        clk,
    input  wire        rst,
    input  wire        sck_i,
    input  wire        mosi_i,
    input  wire        cs_n_i,
    output wire        miso_o,

    // read side
    output wire        fetch,       // strobe (combinational): start reading fetch_addr
    output wire [6:0]  fetch_addr,
    output wire [5:0]  fetch_base,  // fetch_addr[6:1], stable >= 6 clocks before fetch
    output reg  [6:0]  addr,        // address of the word in flight
    input  wire [15:0] rd_word,     // value of register `addr`, valid while load = 1
    output reg         load,        // rd_word is captured at the end of this cycle

    // write side (registered, one cycle after the last bit)
    output reg         wr_en,
    output reg  [6:0]  wr_addr,
    output reg  [15:0] wr_data,

    output reg         err          // pulse: write transaction ended mid-register
);
    // ------------------------------------------------------------------
    // Synchronisers
    reg [2:0] sck_s  = 3'b000;
    reg [1:0] mosi_s = 2'b00;
    reg [1:0] cs_s   = 2'b11;
    reg       cs_d   = 1'b1;
    always @(posedge clk) begin
        sck_s  <= {sck_s[1:0], sck_i};
        mosi_s <= {mosi_s[0], mosi_i};
        cs_s   <= {cs_s[0], cs_n_i};
        cs_d   <= cs_s[1];
    end

    wire active = ~cs_s[1];
    wire rise   = active & sck_s[1] & ~sck_s[2];
    wire mosi   = mosi_s[1];

    // ------------------------------------------------------------------
    reg  [2:0] bitcnt;
    reg  [6:0] sr;
    reg        cmd_phase;
    reg        rw;          // 1 = read
    reg        hb;          // 0 = next data byte is a low byte
    reg  [7:0] shadow;
    reg  [7:0] tx;
    reg  [7:0] hi_byte;

    // Position flags only change on an SCK rise and are registered, so every
    // strobe below is just `rise` ANDed with a flop (the next rise is >= 6
    // clocks away at 8 MHz).
    reg        f_last, f_cmd_rd, f_rd_hi;
    always @(posedge clk) begin
        f_last   <= (bitcnt == 3'd7);
        f_cmd_rd <= (bitcnt == 3'd7) & cmd_phase & sr[6];
        f_rd_hi  <= (bitcnt == 3'd7) & ~cmd_phase & hb & rw;
    end

    wire       byte_end = rise & f_last;
    wire [7:0] rx_byte  = {sr, mosi};

    assign fetch      = rise & (f_cmd_rd | f_rd_hi);
    // addr + 1 is registered: addr changes at least 6 clocks (one SCK bit at
    // 8 MHz) before the next register fetch.
    reg  [6:0] addr_nx;
    always @(posedge clk) addr_nx <= addr + 7'd1;
    assign fetch_addr = cmd_phase ? rx_byte[6:0] : addr_nx;
    assign fetch_base = cmd_phase ? sr[5:0] : addr_nx[6:1];

    assign miso_o     = tx[7];

    always @(posedge clk) begin
        load  <= fetch;
        wr_en <= 1'b0;
        err   <= 1'b0;
        if (rst) begin
            bitcnt    <= 3'd0;
            cmd_phase <= 1'b1;
            rw        <= 1'b0;
            hb        <= 1'b0;
            tx        <= 8'h00;
            addr      <= 7'd0;
            load      <= 1'b0;
        end else if (!active) begin
            if (~cs_d && !cmd_phase && !rw && hb)
                err <= 1'b1;            // CS rose after half a register
            bitcnt    <= 3'd0;
            cmd_phase <= 1'b1;
            hb        <= 1'b0;
            tx        <= 8'h00;
        end else begin
            if (rise) begin
                sr     <= rx_byte[6:0];
                bitcnt <= bitcnt + 3'd1;
                tx     <= {tx[6:0], 1'b0};
                if (byte_end) begin
                    if (cmd_phase) begin
                        cmd_phase <= 1'b0;
                        rw        <= sr[6];
                        addr      <= rx_byte[6:0];
                        hb        <= 1'b0;
                    end else if (!hb) begin
                        hb     <= 1'b1;
                        shadow <= rx_byte;
                        tx     <= hi_byte;
                    end else begin
                        hb <= 1'b0;
                        if (!rw) begin
                            wr_en   <= 1'b1;
                            wr_addr <= addr;
                            wr_data <= {rx_byte, shadow};
                        end
                        addr <= addr_nx;
                    end
                end
            end
            if (load) begin
                tx      <= rd_word[7:0];
                hi_byte <= rd_word[15:8];
            end
        end
    end
endmodule

`default_nettype wire
