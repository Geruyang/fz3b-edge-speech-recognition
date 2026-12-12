// Native binary32 scalar divide, square root and separately rounded 1/sqrt(x).
// Digit recurrences share the remainder and quotient registers. One subtract,
// no variable divide, no memory and no DSP. Subnormal operands/results use FTZ.
module sanm_fp_slow #(
    parameter logic [2:0] OP_MASK = 3'b111   // bit 0 DIV, bit 1 SQRT, bit 2 RSQRT
) (
    input logic clk, rst_n,
    input logic s_valid, output logic s_ready,
    input logic [3:0] s_op,
    input logic [31:0] s_a, s_b,
    output logic m_valid, input logic m_ready, output logic [31:0] m_data
);
    localparam logic [3:0] DIV = 4'd3, SQRT = 4'd4, RSQRT = 4'd8;
    localparam logic [31:0] NAN_WORD = 32'h7fc00000;
    typedef enum logic [2:0] {IDLE, CLASSIFY, DIV_INIT, SQRT_INIT, DIGITS, PACK, RETURN} state_t;
    state_t state;
    logic [31:0] operand_a, operand_b;
    logic [3:0] op;
    logic reciprocal_pending, sqrt_mode, sign_out;
    logic signed [10:0] exp_out;
    logic [4:0] digits_left;
    logic [23:0] divisor;
    logic [26:0] rem_reg;
    logic [24:0] root;
    logic [49:0] radicand;
    logic [26:0] trial, subtractand;
    logic [27:0] difference;
    logic [23:0] mant_a, mant_b;
    logic [7:0] ea, eb;
    logic nan_a, nan_b, inf_a, inf_b;
    logic [24:0] rounded;
    logic signed [10:0] exp_rounded;
    logic [31:0] packed_word;
    logic signed [10:0] unbiased_a;

    assign s_ready = state == IDLE;
    assign m_valid = state == RETURN;
    assign ea = operand_a[30:23];
    assign eb = operand_b[30:23];
    assign mant_a = {1'b1, operand_a[22:0]};
    assign mant_b = {1'b1, operand_b[22:0]};
    assign nan_a = (&ea) && (|operand_a[22:0]);
    assign nan_b = (&eb) && (|operand_b[22:0]);
    assign inf_a = (&ea) && !(|operand_a[22:0]);
    assign inf_b = (&eb) && !(|operand_b[22:0]);
    assign unbiased_a = $signed({3'b0,ea}) - 11'sd127;
    assign trial = sqrt_mode ? {rem_reg[24:0],radicand[49:48]} : {rem_reg[25:0],1'b0};
    assign subtractand = sqrt_mode ? {root,2'b01} : {3'd0,divisor};
    assign difference = {1'b0,trial} - {1'b0,subtractand};
    assign rounded = {1'b0,root[24:1]} +
                     {24'b0,root[0] && ((|rem_reg) || root[1])};
    assign exp_rounded = exp_out + $signed({10'd0,rounded[24]});
    always_comb begin
        if (exp_out <= 0)
            packed_word = {sign_out,31'b0};
        else if (exp_rounded >= 255)
            packed_word = {sign_out,31'h7f800000};
        else
            packed_word = {sign_out,exp_rounded[7:0],rounded[22:0]};
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state <= IDLE;
        end else begin
            unique case (state)
                IDLE: if (s_valid) begin
                    operand_a <= s_a;
                    operand_b <= s_b;
                    op <= s_op;
                    reciprocal_pending <= (s_op == RSQRT);
                    state <= CLASSIFY;
                end
                CLASSIFY: begin
                    state <= RETURN;
                    if ((OP_MASK[0] || OP_MASK[2]) && op == DIV) begin
                        sign_out <= operand_a[31] ^ operand_b[31];
                        if (nan_a || nan_b || (inf_a && inf_b) || (ea == 0 && eb == 0))
                            m_data <= NAN_WORD;
                        else if (inf_a || eb == 0)
                            m_data <= {operand_a[31]^operand_b[31],31'h7f800000};
                        else if (inf_b || ea == 0)
                            m_data <= {operand_a[31]^operand_b[31],31'b0};
                        else state <= DIV_INIT;
                    end else if ((OP_MASK[1] && op == SQRT) || (OP_MASK[2] && op == RSQRT)) begin
                        sign_out <= 1'b0;
                        if (nan_a || (operand_a[31] && ea != 0))
                            m_data <= NAN_WORD;
                        else if (ea == 0)
                            m_data <= {operand_a[31],(op == RSQRT ? 31'h7f800000 : 31'b0)};
                        else if (inf_a)
                            m_data <= (op == RSQRT ? 32'b0 : 32'h7f800000);
                        else state <= SQRT_INIT;
                    end else m_data <= NAN_WORD;
                end
                DIV_INIT: begin
                    sqrt_mode <= 1'b0;
                    divisor <= mant_b;
                    if (mant_a < mant_b) begin
                        rem_reg <= {2'b0,mant_a,1'b0} - {3'b0,mant_b};
                        exp_out <= $signed({3'b0,ea}) - $signed({3'b0,eb}) + 11'sd126;
                    end else begin
                        rem_reg <= {3'b0,mant_a} - {3'b0,mant_b};
                        exp_out <= $signed({3'b0,ea}) - $signed({3'b0,eb}) + 11'sd127;
                    end
                    root <= 25'd1;
                    digits_left <= 5'd24;
                    state <= DIGITS;
                end
                SQRT_INIT: begin
                    sqrt_mode <= 1'b1;
                    exp_out <= (unbiased_a >>> 1) + 11'sd127;
                    radicand <= unbiased_a[0] ? {mant_a,26'b0} : {1'b0,mant_a,25'b0};
                    root <= '0;
                    rem_reg <= '0;
                    digits_left <= 5'd25;
                    state <= DIGITS;
                end
                DIGITS: begin
                    if (sqrt_mode) radicand <= {radicand[47:0],2'b0};
                    rem_reg <= difference[27] ? trial : difference[26:0];
                    root <= {root[23:0],!difference[27]};
                    digits_left <= digits_left - 1'b1;
                    if (digits_left == 1) state <= PACK;
                end
                PACK: begin
                    if (OP_MASK[2] && reciprocal_pending) begin
                        operand_a <= 32'h3f800000;
                        operand_b <= packed_word;
                        op <= DIV;
                        reciprocal_pending <= 1'b0;
                        state <= CLASSIFY;
                    end else begin
                        m_data <= packed_word;
                        state <= RETURN;
                    end
                end
                RETURN: if (m_ready) state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
