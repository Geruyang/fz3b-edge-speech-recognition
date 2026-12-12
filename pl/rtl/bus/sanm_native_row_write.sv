`timescale 1ns/1ps
// Fixed SANM output-tile layouts. Each row owns four 128-bit words; rows are
// either 1536 (QKV) or 2048 (expand) FP32 values apart. All AW use the same
// implicit AXI ID, so a B retires the oldest accepted, data-complete burst.
module sanm_native_row_write (
    input logic clk, rst_n,
    input logic cmd_valid,
    output logic cmd_ready,
    input logic [31:0] base_addr,
    input logic [15:0] beat_count,
    input logic [1:0] row_mode,
    input logic abort,
    input logic s_valid,
    output logic s_ready,
    input logic [127:0] s_data,
    input logic [15:0] s_strb,
    input logic s_last,
    output logic done_valid,
    input logic done_ready,
    output logic done_error,
    output logic awvalid,
    input logic awready,
    output logic [31:0] awaddr,
    output logic [7:0] awlen,
    output logic wvalid,
    input logic wready,
    output logic [127:0] wdata,
    output logic [15:0] wstrb,
    output logic wlast,
    input logic bvalid,
    output logic bready,
    input logic [1:0] bresp
);
    typedef enum logic [2:0] {IDLE, SPAN, CHECK_RANGE, RUN, DONE} state_e;
    state_e state;
    logic expand, wait_for_row, fault;
    logic [7:0] rows_to_issue;
    logic [9:0] words_left;
    logic [25:0] row_base, next_word;
    logic [16:0] last_offset;
    logic [2:0] row_left;
    logic [2:0] pending_b, pending_data, sent_last;
    logic [1:0] tail, head, segment_position;
    logic [1:0] burst_ends[0:3];

    wire [7:0] last_row = rows_to_issue - 1'b1;
    wire [26:0] exclusive_end = {1'b0,row_base} + {10'b0,last_offset} + 27'd4;
    wire [25:0] following_row = row_base + (expand ? 26'd512 : 26'd384);
    wire [2:0] until_page = 3'd4 - {1'b0,next_word[1:0]};
    wire [2:0] chunk = (&next_word[7:2]) && until_page < row_left ? until_page : row_left;
    wire aw_fire = awvalid && awready;
    wire [2:0] burst_words = {1'b0,awlen[1:0]} + 3'd1;
    wire w_fire_last = wvalid && wready && wlast;
    wire b_fire = bvalid && bready;
    wire response_fault = b_fire && bresp != 2'b00;
    wire logical_fire = s_ready && s_valid;
    wire bad_last = logical_fire && (s_last != (words_left == 1));
    wire stop_issue = fault || abort || response_fault || bad_last;
    wire push_data = logical_fire && pending_data != 0;
    wire push_last = push_data && segment_position == burst_ends[head];
    // The V producer raises s_valid only after holding the entire row.
    // Once it presents that row, all four data beats are independent of
    // the V consumer. Wait until older data reservations are discharged
    // before using s_valid as evidence for the next row. A 4 KiB split
    // remains within this same buffered row.
    wire row_can_publish = !wait_for_row || row_left != 3'd4 ||
                           (pending_data == 0 && s_valid);

    assign cmd_ready = rst_n && state == IDLE;
    assign done_valid = rst_n && state == DONE;
    assign done_error = fault;
    assign awaddr = {2'b00,next_word,4'b0000};
    assign bready = rst_n && state == RUN && sent_last != 0;
    // On error, discharge the actor's existing handshake contract locally. The
    // only data sent to AXI belongs to an accepted AW, in original AW order.
    assign s_ready = rst_n && state == RUN && words_left != 0 &&
                     ((pending_data != 0 && (!wvalid || wready)) ||
                      (pending_data == 0 && !awvalid && (fault || abort)));

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state <= IDLE;
            fault <= 1'b0;
            awvalid <= 1'b0;
            wvalid <= 1'b0;
            head <= '0;
            tail <= '0;
            segment_position <= '0;
            pending_b <= '0;
            pending_data <= '0;
            sent_last <= '0;
        end else begin
            if (state != IDLE && state != DONE && (abort || response_fault || bad_last))
                fault <= 1'b1;
            case (state)
                IDLE: if (cmd_valid) begin
                    expand <= row_mode == 2'd2;
                    wait_for_row <= row_mode == 2'd3;
                    words_left <= beat_count[9:0];
                    rows_to_issue <= beat_count[9:2];
                    row_base <= base_addr[29:4];
                    next_word <= base_addr[29:4];
                    row_left <= 3'd4;
                    fault <= abort;
                    if (row_mode == 0 || beat_count == 0 || beat_count > 768 ||
                        beat_count[1:0] != 0 || base_addr[31:30] != 0 || base_addr[3:0] != 0) begin
                        fault <= 1'b1;
                        state <= DONE;
                    end else begin
                        state <= SPAN;
                    end
                end
                SPAN: begin
                    // A short, registered shift/add range check validates even the last
                    // row before the first AW. No run-time multiply or DSP is required.
                    last_offset <= expand ? {last_row,9'b0} :
                                            {1'b0,last_row,8'b0} + {2'b0,last_row,7'b0};
                    state <= CHECK_RANGE;
                end
                CHECK_RANGE: begin
                    if (exclusive_end > 27'h4000000) begin
                        fault <= 1'b1;
                        state <= DONE;
                    end else begin
                        state <= RUN;
                    end
                end
                RUN: begin
                    if (aw_fire) begin
                        awvalid <= 1'b0;
                        burst_ends[tail] <= awlen[1:0];
                        tail <= tail + 1'b1;
                        if (row_left == burst_words) begin
                            rows_to_issue <= rows_to_issue - 1'b1;
                            row_left <= 3'd4;
                            row_base <= following_row;
                            next_word <= following_row;
                        end else begin
                            row_left <= row_left - burst_words;
                            next_word <= next_word + 26'(burst_words);
                        end
                    end else if (!awvalid && !stop_issue && pending_b < 4 &&
                                 rows_to_issue != 0 && row_can_publish) begin
                        awvalid <= 1'b1;
                        awlen <= 8'(chunk) - 8'd1;
                    end
                    if (logical_fire) words_left <= words_left - 1'b1;
                    if (wvalid && wready) wvalid <= 1'b0;
                    if (push_data) begin
                        wvalid <= 1'b1;
                        wdata <= s_data;
                        wstrb <= stop_issue ? 16'b0 : s_strb;
                        wlast <= push_last;
                        segment_position <= push_last ? 2'b00 : segment_position + 1'b1;
                        if (push_last) head <= head + 1'b1;
                    end
                    case ({aw_fire,b_fire})
                        2'b10: pending_b <= pending_b + 1'b1;
                        2'b01: pending_b <= pending_b - 1'b1;
                        default: ;
                    endcase
                    case ({aw_fire,push_last})
                        2'b10: pending_data <= pending_data + 1'b1;
                        2'b01: pending_data <= pending_data - 1'b1;
                        default: ;
                    endcase
                    case ({w_fire_last,b_fire})
                        2'b10: sent_last <= sent_last + 1'b1;
                        2'b01: sent_last <= sent_last - 1'b1;
                        default: ;
                    endcase
                    if (words_left == 0 && !awvalid && (rows_to_issue == 0 || fault) &&
                        pending_b == 0 && pending_data == 0 && !wvalid && sent_last == 0)
                        state <= DONE;
                end
                DONE: if (done_ready) state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule

// P6 keeps the original linear reader/writer. Select one write engine for the
// entire logical command, including the final B and held completion response.
module sanm_native_axi_row_port (
    input logic clk, rst_n,
    input logic rd_cmd_valid,
    output logic rd_cmd_ready,
    input logic [31:0] rd_addr,
    input logic [15:0] rd_beats,
    output logic rd_valid,
    input logic rd_ready,
    output logic [127:0] rd_data,
    output logic rd_last, rd_error,
    output logic rd_done_valid,
    input logic rd_done_ready,
    output logic rd_done_error,
    input logic [1:0] wr_row_mode,
    input logic wr_row_abort,
    input logic wr_cmd_valid,
    output logic wr_cmd_ready,
    input logic [31:0] wr_addr,
    input logic [15:0] wr_beats,
    input logic wr_valid,
    output logic wr_ready,
    input logic [127:0] wr_data,
    input logic [15:0] wr_strb,
    input logic wr_last,
    output logic wr_done_valid,
    input logic wr_done_ready,
    output logic wr_done_error,
    output logic arvalid,
    input logic arready,
    output logic [31:0] araddr,
    output logic [7:0] arlen,
    input logic rvalid,
    output logic rready,
    input logic [127:0] rdata,
    input logic rlast,
    input logic [1:0] rresp,
    output logic awvalid,
    input logic awready,
    output logic [31:0] awaddr,
    output logic [7:0] awlen,
    output logic wvalid,
    input logic wready,
    output logic [127:0] wdata,
    output logic [15:0] wstrb,
    output logic wlast,
    input logic bvalid,
    output logic bready,
    input logic [1:0] bresp
);
    typedef struct packed {
        logic cmd_ready, ready, done_valid, done_error;
        logic awvalid;
        logic [31:0] awaddr;
        logic [7:0] awlen;
        logic wvalid, wlast;
        logic [127:0] wdata;
        logic [15:0] wstrb;
        logic bready;
    } write_path_t;

    write_path_t linear, rows, selected;
    logic busy, batch;
    wire use_rows = busy ? batch : wr_row_mode != 2'b00;
    assign selected = use_rows ? rows : linear;
    assign wr_cmd_ready = !busy && selected.cmd_ready;
    assign wr_ready = selected.ready;
    assign wr_done_valid = selected.done_valid;
    assign wr_done_error = selected.done_error;
    assign awvalid = selected.awvalid;
    assign awaddr = selected.awaddr;
    assign awlen = selected.awlen;
    assign wvalid = selected.wvalid;
    assign wlast = selected.wlast;
    assign wdata = selected.wdata;
    assign wstrb = selected.wstrb;
    assign bready = selected.bready;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            busy <= 1'b0;
            batch <= 1'b0;
        end else if (wr_cmd_valid && wr_cmd_ready) begin
            busy <= 1'b1;
            batch <= use_rows;
        end else if (wr_done_valid && wr_done_ready) begin
            busy <= 1'b0;
        end
    end

    sanm_native_axi_port #(.DATA_BITS(128)) linear_port (
        .wr_cmd_valid(wr_cmd_valid && !busy && !use_rows), .wr_cmd_ready(linear.cmd_ready),
        .wr_valid(wr_valid && !use_rows), .wr_ready(linear.ready),
        .wr_done_valid(linear.done_valid), .wr_done_error(linear.done_error),
        .wr_done_ready(wr_done_ready && !use_rows),
        .awvalid(linear.awvalid), .awaddr(linear.awaddr), .awlen(linear.awlen), .awready(awready && !use_rows),
        .wvalid(linear.wvalid), .wdata(linear.wdata), .wstrb(linear.wstrb),
        .wlast(linear.wlast), .wready(wready && !use_rows),
        .bvalid(bvalid && !use_rows), .bready(linear.bready), .*
    );

    sanm_native_row_write row_writer (
        .clk, .rst_n, .row_mode(wr_row_mode), .abort(wr_row_abort),
        .cmd_valid(wr_cmd_valid && !busy && use_rows), .cmd_ready(rows.cmd_ready),
        .base_addr(wr_addr), .beat_count(wr_beats),
        .s_valid(wr_valid && use_rows), .s_ready(rows.ready),
        .s_data(wr_data), .s_strb(wr_strb), .s_last(wr_last),
        .done_valid(rows.done_valid), .done_ready(wr_done_ready && use_rows), .done_error(rows.done_error),
        .awvalid(rows.awvalid), .awready(awready && use_rows), .awaddr(rows.awaddr), .awlen(rows.awlen),
        .wvalid(rows.wvalid), .wready(wready && use_rows), .wdata(rows.wdata), .wstrb(rows.wstrb), .wlast(rows.wlast),
        .bvalid(bvalid && use_rows), .bready(rows.bready), .bresp
    );
endmodule
