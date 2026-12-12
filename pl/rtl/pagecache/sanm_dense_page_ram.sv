// Row-major fill: each write carries four consecutive channel codes of one row.
// Both reader halves address the same frame group but may select different K.
// This cache is filled before issue. Reads and writes are mutually exclusive.
module sanm_dense_page_ram #(parameter int ROW_PAIRS=8,
    parameter bit EXCLUSIVE_FILL=1'b0) (
    input  logic clk,
    input  logic [11:0] features,
    input  logic store_valid,
    input  logic [7:0] store_row,
    input  logic [10:0] store_channel,
    input  logic [31:0] store_codes,
    input  logic fetch,
    input  logic [3:0] read_group,
    input  logic [10:0] read_low, read_high,
    output logic [ROW_PAIRS*16-1:0] activation
);
    // Shapes supported by the four projections. K is in bytes; RAM addresses
    // count quartets, with a common row-group pitch of 128, 140 or 512 words.
    function automatic logic [11:0] address_word(
        input logic [3:0] frame_group, input logic [10:0] k, input logic [11:0] width);
        logic [10:0] base560;
        // Decode the variable 140-word stride without a multiplier.
        unique case (frame_group)
            1: base560=140;   2: base560=280;   3: base560=420;
            4: base560=560;   5: base560=700;   6: base560=840;
            7: base560=980;   8: base560=1120;  9: base560=1260;
            10: base560=1400; 11: base560=1540;
            default: base560=0;
        endcase
        if (width == 2048) return {frame_group[2:0], k[10:2]};
        if (width == 560) return {1'b0, base560 + {3'b000,k[9:2]}};
        return {1'b0,frame_group,k[8:2]};
    endfunction

    localparam int ROWS = 2*ROW_PAIRS;
    localparam int LONG_ROWS = 6*ROWS;
    localparam int SHORT_GROUPS = (192+ROWS-1)/ROWS;
    logic [3:0] store_group, store_bank;
    logic [11:0] wr_addr, lo_addr, hi_addr;
    logic width_valid, write_fire, group_valid, lo_read, hi_read;
    logic [1:0] lo_byte, hi_byte;
    logic lo_live, hi_live;
    assign width_valid = (features==512 || features==560 || features==2048);
    // The dense actor owns loading until the final quantized output drains.
    // Generic callers keep read priority when fill and fetch coincide.
    assign write_fire = store_valid && (EXCLUSIVE_FILL || !fetch) && width_valid && store_channel[1:0]==0 &&
                        {1'b0,store_channel}<features &&
                        (features==2048 ? store_row<LONG_ROWS : store_row<192);
    assign group_valid = width_valid && (features==2048 ? read_group<6 : read_group<SHORT_GROUPS);
    assign lo_read = fetch && group_valid && {1'b0,read_low}<features;
    assign hi_read = fetch && group_valid && {1'b0,read_high}<features;
    assign wr_addr = address_word(store_group,store_channel,features);
    assign lo_addr = address_word(read_group,read_low,features);
    assign hi_addr = address_word(read_group,read_high,features);
    always_ff @(posedge clk) if (fetch) begin
        lo_byte <= read_low[1:0]; hi_byte <= read_high[1:0];
        lo_live <= lo_read; hi_live <= hi_read;
    end

    if (ROW_PAIRS==8) begin : quad_layout
        // Four groups of four rows. Split each 6144x64 logical bank at the
        // low address bit to accept two successive words on one fill clock.
        assign store_group = store_row[7:4];
        assign store_bank = {2'b0,store_row[3:2]};
        for (genvar b=0;b<4;b++) begin : bank
            localparam bit UPPER = b>=2;
            logic [1:0] channel_q;
            logic [63:0] read_q[2];
            assign channel_q = UPPER ? hi_byte : lo_byte;
            for (genvar half=0;half<2;half++) begin : pair_of_channels
                logic read_enable, write_enable;
                logic [11:0] read_address;
                logic [1:0] selected_segment;
                logic [63:0] segment_q[3];
                assign read_enable = UPPER ? (hi_read && read_high[1]==half) :
                                             (lo_read && read_low[1]==half);
                assign write_enable = write_fire && store_bank==b;
                assign read_address = UPPER ? hi_addr : lo_addr;
                // Explicit 1024-word slices fit two RAMB36s each. An inferred
                // 3072x64 byte-write RAM otherwise rounds up to 4096 words.
                for (genvar seg=0;seg<3;seg++) begin : depth_slice
                    (* ram_style="block" *) logic [63:0] mem[0:1023];
                    for (genvar byte_idx=0;byte_idx<8;byte_idx++) begin : byte_write
                        localparam int SOURCE_BYTE = half*2 + byte_idx/4;
                        always_ff @(posedge clk)
                            if (write_enable && wr_addr[11:10]==seg && store_row[1:0]==(byte_idx%4))
                                mem[wr_addr[9:0]][8*byte_idx+:8] <= store_codes[SOURCE_BYTE*8+:8];
                    end
                    always_ff @(posedge clk)
                        if (read_enable && read_address[11:10]==seg)
                            segment_q[seg] <= mem[read_address[9:0]];
                end
                always_ff @(posedge clk) if (read_enable) selected_segment <= read_address[11:10];
                assign read_q[half] = segment_q[selected_segment];
            end
            for (genvar f=0;f<4;f++) begin : row
                logic [7:0] byte0, byte1;
                assign byte0 = channel_q[0] ? read_q[0][32+8*f+:8] : read_q[0][8*f+:8];
                assign byte1 = channel_q[0] ? read_q[1][32+8*f+:8] : read_q[1][8*f+:8];
                assign activation[(4*b+f)*8+:8] = (UPPER ? hi_live : lo_live) ?
                                                  (channel_q[1]?byte1:byte0) : 8'b0;
            end
        end
    end else if (ROW_PAIRS==9) begin : guarded_layout
        // Each adjacent pair of rows shares one 3072x64 logical bank. The two
        // independent 32-bit row slices each use three mixed-width RAMB36E2s.
        // A pair index 0..95 maps to its group and bank through a small ROM;
        // division below is evaluated only for elaboration-time constants.
        wire [7:0] row_map[0:127];
        for (genvar p=0;p<128;p++) begin : address_map
            assign row_map[p] = {4'(p/9),4'(p%9)};
        end
        assign {store_group,store_bank} = row_map[store_row[7:1]];
        logic live_output;
        always_ff @(posedge clk) live_output <= fetch;
        for (genvar b=0;b<9;b++) begin : bank
            localparam bit UPPER = b>=5;
            for (genvar f=0;f<2;f++) begin : row
                logic writing, reading;
                logic [11:0] address;
                logic [31:0] raw;
                logic [1:0] channel_q;
                logic [7:0] selected, held;
                assign writing = write_fire && store_bank==b && store_row[0]==f;
                assign reading = UPPER ? hi_read : lo_read;
                assign address = writing ? wr_addr : (UPPER ? hi_addr : lo_addr);
                sanm_guard_scratch #(.WIDTH(32)) words(
                    .clk, .ce(writing || reading), .we(writing), .address,
                    .data(store_codes), .result(raw)
                );
                assign channel_q = UPPER ? hi_byte : lo_byte;
                assign selected = (UPPER ? hi_live : lo_live) ? raw[channel_q*8+:8] : 8'b0;
                // READ_FIRST also updates the primitive output on writes.
                // Preserve only the last externally visible byte of each lane.
                always_ff @(posedge clk) if (live_output && !fetch) held <= selected;
                assign activation[(2*b+f)*8+:8] = live_output ? selected : held;
            end
        end
    end else begin : unsupported
        initial $error("sanm_dense_page_ram expects eight or nine row pairs");
    end
endmodule
