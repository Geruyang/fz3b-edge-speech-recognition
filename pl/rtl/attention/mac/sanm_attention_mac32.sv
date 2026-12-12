// Each lane accepts one signed term per enabled clock. QK uses 8 x 8;
// PV supplies the unsigned 16-bit probability with a leading zero.
module sanm_attention_products32 #(
    parameter int LEFT_BITS = 8
) (
    input  logic clk,
    input  logic enable,
    input  logic [32*LEFT_BITS-1:0] lhs,
    input  logic [255:0] rhs,
    output logic signed [LEFT_BITS+7:0] product [0:31]
);
    for (genvar lane=0; lane<32; lane++) begin : mul
        logic signed [LEFT_BITS-1:0] a;
        logic signed [7:0] b;
        assign a = $signed(lhs[lane*LEFT_BITS +: LEFT_BITS]);
        assign b = $signed(rhs[lane*8 +: 8]);
        always_ff @(posedge clk) begin
            if (enable) product[lane] <= a*b;
        end
    end
endmodule

module sanm_attention_sum_stage #(
    parameter int N = 16,
    parameter int W = 16
) (
    input logic clk, enable,
    input logic signed [W-1:0] operands [0:2*N-1],
    output logic signed [W:0] sums [0:N-1]
);
    for (genvar pair=0; pair<N; pair++) begin : add
        logic signed [W-1:0] left, right;
        assign left = operands[2*pair];
        assign right = operands[2*pair+1];
        always_ff @(posedge clk) begin
            if (enable)
                sums[pair] <= $signed({left[W-1], left}) + $signed({right[W-1], right});
        end
    end
endmodule

module sanm_qk_mac32 #(
    parameter int TAG_WIDTH = 16
) (
    input  logic clk, rst,
    input  logic in_valid,
    output logic in_ready,
    input  logic in_first, in_last,
    input  logic [TAG_WIDTH-1:0] in_tag,
    input  logic [255:0] in_q, in_k,
    output logic out_valid,
    input  logic out_ready,
    output logic [TAG_WIDTH-1:0] out_tag,
    output logic signed [31:0] out_dot
);
    logic completed, advance;
    logic [5:0] valid_pipe, first_pipe, last_pipe;
    logic [TAG_WIDTH-1:0] tag_pipe [0:5];
    logic signed [15:0] product [0:31];
    logic signed [16:0] sums_2 [0:15];
    logic signed [17:0] sums_4 [0:7];
    logic signed [18:0] sums_8 [0:3];
    logic signed [19:0] sums_16 [0:1];
    logic signed [20:0] sums_32 [0:0];
    assign advance = !rst && (!completed || out_ready);
    assign in_ready = advance;
    assign out_valid = !rst && completed;

    sanm_attention_products32 #(.LEFT_BITS(8)) multiply (
        .clk, .enable(advance && in_valid), .lhs(in_q), .rhs(in_k), .product
    );
    sanm_attention_sum_stage #(.N(16),.W(16)) reduce_2
        (.clk, .enable(advance && valid_pipe[0]), .operands(product), .sums(sums_2));
    sanm_attention_sum_stage #(.N(8),.W(17)) reduce_4
        (.clk, .enable(advance && valid_pipe[1]), .operands(sums_2), .sums(sums_4));
    sanm_attention_sum_stage #(.N(4),.W(18)) reduce_8
        (.clk, .enable(advance && valid_pipe[2]), .operands(sums_4), .sums(sums_8));
    sanm_attention_sum_stage #(.N(2),.W(19)) reduce_16
        (.clk, .enable(advance && valid_pipe[3]), .operands(sums_8), .sums(sums_16));
    sanm_attention_sum_stage #(.N(1),.W(20)) reduce_32
        (.clk, .enable(advance && valid_pipe[4]), .operands(sums_16), .sums(sums_32));
    logic signed [31:0] beat_sum;
    assign beat_sum = {{11{sums_32[0][20]}}, sums_32[0]};
    always_ff @(posedge clk) begin
        if (rst) begin
            valid_pipe <= '0;
            completed <= 1'b0;
        end else if (advance) begin
            valid_pipe <= {valid_pipe[4:0], in_valid};
            first_pipe <= {first_pipe[4:0], in_first};
            last_pipe <= {last_pipe[4:0], in_last};
            if (in_valid) tag_pipe[0] <= in_tag;
            for (int level=1; level<=5; level++) begin
                if (valid_pipe[level-1]) tag_pipe[level] <= tag_pipe[level-1];
            end
            completed <= valid_pipe[5] && last_pipe[5];
            if (valid_pipe[5]) begin
                out_dot <= first_pipe[5] ? beat_sum : out_dot + beat_sum;
                if (last_pipe[5]) out_tag <= tag_pipe[5];
            end
        end
    end
endmodule

module sanm_pv_mac32 #(
    parameter int TAG_WIDTH = 16
) (
    input  logic clk, rst,
    input  logic in_valid,
    output logic in_ready,
    input  logic in_first, in_last,
    input  logic [TAG_WIDTH-1:0] in_tag,
    input  logic [15:0] in_probability,
    input  logic [255:0] in_v,
    output logic out_valid,
    input  logic out_ready,
    output logic [TAG_WIDTH-1:0] out_tag,
    output logic [1023:0] out_sums
);
    logic completed, advance, valid_pipe, first_pipe, last_pipe;
    logic operand_valid, operand_first, operand_last;
    logic [TAG_WIDTH-1:0] operand_tag, tag_pipe;
    logic [15:0] operand_probability;
    logic [255:0] operand_v;
    logic signed [24:0] product [0:31];
    assign advance = !rst && (!completed || out_ready);
    assign in_ready = advance;
    assign out_valid = !rst && completed;
    sanm_attention_products32 #(.LEFT_BITS(17)) multiply (
        .clk, .enable(advance && operand_valid),
        .lhs({32{1'b0, operand_probability}}), .rhs(operand_v), .product
    );
    for (genvar lane=0; lane<32; lane++) begin : accumulate
        logic signed [31:0] value, term;
        assign term = {{7{product[lane][24]}}, product[lane]};
        always_ff @(posedge clk) begin
            if (advance && valid_pipe)
                value <= first_pipe ? term : value + term;
        end
        assign out_sums[lane*32 +: 32] = value;
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            operand_valid <= 1'b0;
            valid_pipe <= 1'b0;
            completed <= 1'b0;
        end else if (advance) begin
            operand_valid <= in_valid;
            if (in_valid) begin
                operand_probability <= in_probability;
                operand_v <= in_v;
                operand_first <= in_first;
                operand_last <= in_last;
                operand_tag <= in_tag;
            end
            valid_pipe <= operand_valid;
            if (operand_valid) begin
                first_pipe <= operand_first;
                last_pipe <= operand_last;
                tag_pipe <= operand_tag;
            end
            completed <= valid_pipe && last_pipe;
            if (valid_pipe && last_pipe) out_tag <= tag_pipe;
        end
    end
endmodule

