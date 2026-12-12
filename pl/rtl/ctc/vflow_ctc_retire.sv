// Consume restored FP32 logits, one 16-class packet for a single frame.
// Packet order is class tile outer, frame inner. Results become public on commit.
module vflow_ctc_retire (
    input logic clk, rst, abort_job, submit,
    input logic [7:0] rows,
    input logic [14:0] classes,
    output logic idle, fault, commit_ready,
    input logic commit,
    input logic s_valid,
    output logic s_ready,
    input logic [7:0] s_row,
    input logic [10:0] s_tile,
    input logic [511:0] s_scores,
    output logic winner_valid,
    input logic winner_ready,
    output logic [7:0] winner_row,
    output logic [14:0] winner_class,
    output logic [31:0] winner_bits,
    output logic audit_valid,
    output logic [7:0] audit_row,
    output logic [14:0] audit_class,
    output logic [31:0] audit_bits
);
    typedef enum logic [2:0] {Idle, Run, AwaitCommit, Publish, Failed} state_t;
    state_t state;
    typedef struct packed {
        logic [31:0] bits;
        logic [14:0] id;
    } winner_t;
    (* ram_style="block" *) logic [46:0] best_mem[0:191];
    winner_t prior, candidate, updated, memory_result, forwarded;
    logic use_forward;
    logic [7:0] last_row, next_row, row_q;
    logic [10:0] last_tile, next_tile, tile_q;
    logic [3:0] last_lane, lane, end_lane;
    logic [511:0] history;
    logic busy, all_accepted;
    logic [31:0] word_bits;

    // Normalize the sign of zero only for comparison, preserving its output bits.
    function automatic logic [31:0] order_key(input logic [31:0] bits);
        if (bits[30:0] == 0) return 32'h80000000;
        return bits[31] ? ~bits : (bits ^ 32'h80000000);
    endfunction
    assign word_bits = history[31:0];
    assign candidate = {word_bits, tile_q, lane};
    always_comb begin
        winner_t predecessor;
        predecessor = lane != 0 ? prior : (use_forward ? forwarded : memory_result);
        updated = predecessor;
        if ((tile_q == 0 && lane == 0) || order_key(word_bits) > order_key(predecessor.bits))
            updated = candidate;
    end
    wire consumed_row = busy && lane == end_lane;
    wire malformed_word = busy && word_bits[30:23] == 8'hff;
    assign idle = state == Idle;
    assign fault = state == Failed;
    assign commit_ready = state == AwaitCommit && !abort_job && !rst;
    assign s_ready = state == Run && !all_accepted && !abort_job && !rst &&
                     (!busy || consumed_row);
    wire packet = s_valid && s_ready;
    wire wrong_tag = packet && (s_row != next_row || s_tile != next_tile);
    assign audit_valid = state == Run && busy && !rst && !abort_job && !wrong_tag && !malformed_word;
    assign audit_row = row_q;
    assign audit_class = {tile_q,lane};
    assign audit_bits = word_bits;
    assign winner_valid = state == Publish && !rst;
    assign winner_class = memory_result.id;
    assign winner_bits = memory_result.bits;
    wire save_best = state == Run && consumed_row && !wrong_tag && !malformed_word && !abort_job && !rst;
    wire read_best = packet || (commit_ready && commit) ||
                     (winner_valid && winner_ready && winner_row != last_row);
    wire [7:0] read_addr = packet ? s_row :
                           state == AwaitCommit ? 8'd0 : winner_row + 1'b1;
    always_ff @(posedge clk) begin
        if (save_best) best_mem[row_q] <= updated;
        if (read_best) memory_result <= best_mem[read_addr];
    end

    always_ff @(posedge clk) begin
        // Once committed, output remains stable under external backpressure.
        if (rst || (abort_job && state != Publish)) begin
            state <= Idle;
            busy <= 0;
            all_accepted <= 0;
        end else case (state)
            Idle: if (submit) begin
                if (rows == 0 || rows > 192 || classes == 0 || classes > 25055)
                    state <= Failed;
                else begin
                    state <= Run;
                    last_row <= rows - 1'b1;
                    {last_tile,last_lane} <= classes - 1'b1;
                    next_row <= 0;
                    next_tile <= 0;
                    all_accepted <= 0;
                    busy <= 0;
                end
            end
            Run: if (wrong_tag || malformed_word) begin
                state <= Failed;
                busy <= 0;
            end else begin
                if (busy) begin
                    if (consumed_row) begin
                        busy <= 0;
                        if (all_accepted) state <= AwaitCommit;
                    end else begin
                        prior <= updated;
                        history <= {32'b0, history[511:32]};
                        lane <= lane + 1'b1;
                    end
                end
                if (packet) begin
                    history <= s_scores;
                    row_q <= s_row;
                    tile_q <= s_tile;
                    lane <= 0;
                    end_lane <= s_tile == last_tile ? last_lane : 4'd15;
                    // Forward the final lane when a one-frame job revisits that frame.
                    use_forward <= consumed_row && s_row == row_q;
                    if (consumed_row && s_row == row_q) forwarded <= updated;
                    busy <= 1;
                    if (next_row == last_row) begin
                        next_row <= 0;
                        next_tile <= next_tile + 1'b1;
                        if (s_tile == last_tile) all_accepted <= 1;
                    end else next_row <= next_row + 1'b1;
                end
            end
            AwaitCommit: if (commit) begin winner_row <= 0; state <= Publish; end
            Publish: if (winner_ready) begin
                if (winner_row == last_row) state <= Idle;
                else winner_row <= winner_row + 1'b1;
            end
            Failed: state <= Failed;
            default: state <= Failed;
        endcase
    end
endmodule
