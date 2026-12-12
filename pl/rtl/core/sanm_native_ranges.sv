// Relay extrema directly between producers and the next projection. Equal
// keys take the later word, including the two encodings of zero.
module sanm_native_ranges (
    input logic clk, rst_n,
    input logic job_start,
    input logic [3:0] phase,
    input logic norm_done, dense_done,
    input logic [31:0] norm_lo, norm_hi, dense_lo, dense_hi,
    input logic range_valid,
    output logic range_ready,
    input logic [1:0] range_head,
    input logic [31:0] range_lo, range_hi,
    output logic attention_ranges_ok,
    output logic [31:0] dense_input_lo, dense_input_hi, final_lo, final_hi
);
    logic [2:0] head_count;
    logic broken_order;
    logic [31:0] ctx_lo, ctx_hi, norm_range_lo, norm_range_hi, expand_hi;
    function automatic logic [31:0] key(input logic [31:0] f);
        if (f[30:0] == 0) return 32'h80000000;
        return f ^ (f[31] ? 32'hffffffff : 32'h80000000);
    endfunction
    assign range_ready = phase == 2;
    wire accept_range = range_ready && range_valid;
    wire next_expected = head_count < 4 && range_head == head_count[1:0];
    assign attention_ranges_ok = !broken_order &&
        ((head_count == 4 && !accept_range) ||
         (head_count == 3 && accept_range && next_expected));
    assign dense_input_lo = phase == 3 ? ctx_lo : phase == 6 ? 32'd0 : norm_range_lo;
    assign dense_input_hi = phase == 3 ? ctx_hi : phase == 6 ? expand_hi : norm_range_hi;
    always_ff @(posedge clk) begin
        if (!rst_n || job_start) begin
            head_count <= '0;
            broken_order <= 1'b0;
            ctx_lo <= 0;
            ctx_hi <= 0;
        end else if (accept_range) begin
            if (head_count < 4) head_count <= head_count + 1'b1;
            if (!next_expected) broken_order <= 1'b1;
            if (key(range_lo) <= key(ctx_lo)) ctx_lo <= range_lo;
            if (key(range_hi) >= key(ctx_hi)) ctx_hi <= range_hi;
        end
        if (norm_done) begin
            norm_range_lo <= norm_lo;
            norm_range_hi <= norm_hi;
        end
        if (dense_done && phase == 5) expand_hi <= dense_hi;
        if (dense_done && phase == 6) begin
            final_lo <= dense_lo;
            final_hi <= dense_hi;
        end
    end
endmodule
