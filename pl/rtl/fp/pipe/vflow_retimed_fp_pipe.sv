// Fixed-latency binary32 add, subtract and multiply for the SANM streaming actors.
// Exponent-zero operands and exponent-underflow results follow the frozen FPO's
// signed-zero convention. An unsupported opcode returns the canonical quiet NaN.
module vflow_retimed_fp_pipe #(
    parameter logic [2:0] OP_MASK = 3'b111
) (
    input  logic        clk, rst_n,
    input  logic        s_valid,
    output logic        s_ready,
    input  logic [1:0]  s_op,
    input  logic [31:0] s_a, s_b,
    output logic        m_valid,
    input  logic        m_ready,
    output logic [31:0] m_data
);
    typedef enum logic [1:0] {FINITE, ZERO, INF, NAN_VAL} kind_t;
    typedef struct packed {
        logic mul, sign_bit;
        kind_t kind;
    } meta_t;
    localparam int STAGES = 8;
    logic [STAGES-1:0] valid;
    logic [STAGES-1:0] update;
    assign m_valid = valid[STAGES-1];
    // Each physical stage owns its enable. Space anywhere downstream lets a
    // token advance by one register, including while the output is stalled.
    for (genvar i=0; i<STAGES; i++) begin : stage_valid
        assign update[i] = m_ready || !(&valid[STAGES-1:i]);
        if (i == 0) begin : first
            always_ff @(posedge clk) begin
                if (!rst_n) valid[i] <= 1'b0;
                else if (update[i]) valid[i] <= s_valid;
            end
        end else begin : rest
            always_ff @(posedge clk) begin
                if (!rst_n) valid[i] <= 1'b0;
                else if (update[i]) valid[i] <= valid[i-1];
            end
        end
    end
    assign s_ready = rst_n && update[0];

    // Compare signless magnitudes and treat every exponent-zero input as zero.
    // Only sign and class are carried for special values.
    logic sub, mul, enabled, a_zero, b_zero, a_inf, b_inf, any_nan, b_sign;
    logic [7:0] a_exp, b_exp;
    assign a_exp = s_a[30:23];
    assign b_exp = s_b[30:23];
    assign a_zero = a_exp == 0;
    assign b_zero = b_exp == 0;
    assign a_inf = a_exp == 8'hff && s_a[22:0] == 0;
    assign b_inf = b_exp == 8'hff && s_b[22:0] == 0;
    assign any_nan = (a_exp == 8'hff && |s_a[22:0]) || (b_exp == 8'hff && |s_b[22:0]);
    assign sub = OP_MASK[1] && s_op == 2'd1;
    assign mul = OP_MASK == 3'b100 || (OP_MASK[2] && s_op == 2'd2);
    assign b_sign = s_b[31] ^ sub;
    assign enabled = (OP_MASK[0] && s_op == 0) || sub || (OP_MASK[2] && s_op == 2'd2);

    logic [30:0] amag0, bmag0;
    logic a_sign0, b_sign0, mul0, enabled0;
    logic a_zero0, b_zero0, a_maxexp0, b_maxexp0, a_fraction0, b_fraction0;
    meta_t meta0, meta1, meta2, meta3, meta4, meta5, meta6;

    // Move special-case decisions to the existing stage 0 -> stage 1 interval.
    // Keep the complete classification inputs with their transaction on update[0].
    always_ff @(posedge clk) if (update[0]) begin
        amag0 <= a_zero ? '0 : s_a[30:0];
        bmag0 <= b_zero ? '0 : s_b[30:0];
        a_sign0 <= s_a[31];
        b_sign0 <= b_sign;
        mul0 <= mul;
        enabled0 <= enabled;
        a_zero0 <= a_zero;
        b_zero0 <= b_zero;
        a_maxexp0 <= &a_exp;
        b_maxexp0 <= &b_exp;
        a_fraction0 <= |s_a[22:0];
        b_fraction0 <= |s_b[22:0];
    end

    wire a_inf0 = a_maxexp0 && !a_fraction0;
    wire b_inf0 = b_maxexp0 && !b_fraction0;
    wire any_nan0 = (a_maxexp0 && a_fraction0) || (b_maxexp0 && b_fraction0);
    always_comb begin
        meta0.mul = mul0;
        if (mul0) meta0.sign_bit = a_sign0 ^ b_sign0;
        else if (a_inf0 || b_inf0) meta0.sign_bit = a_inf0 ? a_sign0 : b_sign0;
        else meta0.sign_bit = a_sign0 && b_sign0;
        if (!enabled0 || any_nan0 || (mul0 && ((a_zero0 && b_inf0) || (b_zero0 && a_inf0))) ||
            (!mul0 && a_inf0 && b_inf0 && (a_sign0 != b_sign0))) meta0.kind = NAN_VAL;
        else if (a_inf0 || b_inf0) meta0.kind = INF;
        else if (mul0 ? (a_zero0 || b_zero0) : (a_zero0 && b_zero0)) meta0.kind = ZERO;
        else meta0.kind = FINITE;
    end

    logic swap0;
    logic [23:0] mant_a0, mant_b0;
    assign swap0 = amag0 < bmag0;
    assign mant_a0 = {|amag0[30:23], amag0[22:0]};
    assign mant_b0 = {|bmag0[30:23], bmag0[22:0]};
    logic [23:0] hi1, lo1, ma1, mb1;
    logic [7:0] distance1;
    logic difference1, difference2;
    logic signed [9:0] exponent1, exponent2, exponent3, exponent4, exponent5, exponent6;
    always_ff @(posedge clk) if (update[1]) begin
        meta1 <= meta0;
        if ((OP_MASK != 3'b100) && !meta0.mul && meta0.kind == FINITE) meta1.sign_bit <= swap0 ? b_sign0 : a_sign0;
        difference1 <= a_sign0 != b_sign0;
        hi1 <= swap0 ? mant_b0 : mant_a0;
        lo1 <= swap0 ? mant_a0 : mant_b0;
        distance1 <= swap0 ? bmag0[30:23]-amag0[30:23] : amag0[30:23]-bmag0[30:23];
        if ((OP_MASK == 3'b100) || meta0.mul)
            exponent1 <= $signed({2'b00, amag0[30:23]}) + $signed({2'b00, bmag0[30:23]}) - 10'sd127;
        else exponent1 <= $signed({2'b00, (swap0 ? bmag0[30:23] : amag0[30:23])});
        ma1 <= mant_a0;
        mb1 <= mant_b0;
    end

    function automatic logic [26:0] shift_jam(input logic [26:0] x, input logic [7:0] shift);
        logic [26:0] v;
        logic lost;
        v = x;
        lost = 0;
        for (int i=0; i<5; i++) begin
            if (shift[i]) begin
                lost = lost || |(v & ((27'd1 << (1<<i))-1'b1));
                v = v >> (1<<i);
            end
        end
        if (|shift[7:5]) return {26'b0, |x};
        return {v[26:1], v[0] || lost};
    endfunction

    logic [26:0] high2, aligned2;
    (* use_dsp = "yes" *) logic [40:0] product_low2;
    (* use_dsp = "yes" *) logic [30:0] product_high2;
    always_ff @(posedge clk) if (update[2]) begin
        meta2 <= meta1;
        exponent2 <= exponent1;
        difference2 <= difference1;
        high2 <= {hi1, 3'b0};
        aligned2 <= shift_jam({lo1, 3'b0}, distance1);
        product_low2 <= ma1 * mb1[16:0];
        product_high2 <= ma1 * mb1[23:17];
    end

    logic [27:0] sum3;
    logic [47:0] product3;
    always_ff @(posedge clk) if (update[3]) begin
        meta3 <= meta2;
        exponent3 <= exponent2;
        sum3 <= difference2 ? ({1'b0, high2} - {1'b0, aligned2})
                            : ({1'b0, high2} + {1'b0, aligned2});
        product3 <= {7'b0, product_low2} + {product_high2, 17'b0};
    end

    function automatic logic [4:0] leading_zeros(input logic [26:0] x);
        logic [31:0] v;
        logic [4:0] n;
        v = {x, 5'b0};
        n = 0;
        for (int i=4; i>=0; i--) begin
            if ((v >> (32-(1<<i))) == 0) begin
                n[i] = 1;
                v = v << (1<<i);
            end
        end
        return n;
    endfunction

    logic [26:0] significand4, significand5;
    logic [4:0] left4;
    always_ff @(posedge clk) if (update[4]) begin
        meta4 <= meta3;
        left4 <= '0;
        if ((OP_MASK == 3'b100) || meta3.mul) begin
            if (product3[47]) begin
                significand4 <= {product3[47:22], |product3[21:0]};
                exponent4 <= exponent3 + 10'sd1;
            end else begin
                significand4 <= {product3[46:21], |product3[20:0]};
                exponent4 <= exponent3;
            end
        end else if (sum3[27]) begin
            significand4 <= {sum3[27:2], |sum3[1:0]};
            exponent4 <= exponent3 + 10'sd1;
        end else begin
            significand4 <= sum3[26:0];
            left4 <= leading_zeros(sum3[26:0]);
            exponent4 <= exponent3;
            if (sum3 == 0 && meta3.kind == FINITE) begin
                meta4.kind <= ZERO;
                meta4.sign_bit <= 1'b0;
            end
        end
    end

    always_ff @(posedge clk) if (update[5]) begin
        meta5 <= meta4;
        significand5 <= significand4 << left4;
        exponent5 <= exponent4 - $signed({5'b0, left4});
    end

    logic [24:0] rounded6;
    logic increment5;
    assign increment5 = significand5[2] && (|significand5[1:0] || significand5[3]);
    always_ff @(posedge clk) if (update[6]) begin
        meta6 <= meta5;
        if (meta5.kind == FINITE && exponent5 <= 0) meta6.kind <= ZERO;
        rounded6 <= {1'b0, significand5[26:3]} + {24'b0, increment5};
        exponent6 <= exponent5;
    end

    logic [7:0] final_exponent;
    assign final_exponent = exponent6[7:0] + {7'b0, rounded6[24]};
    always_ff @(posedge clk) if (update[7]) begin
        unique case (meta6.kind)
            ZERO: m_data <= {meta6.sign_bit, 31'b0};
            INF: m_data <= {meta6.sign_bit, 8'hff, 23'b0};
            NAN_VAL: m_data <= 32'h7fc00000;
            default: begin
                if (exponent6 >= 10'sd255 || (exponent6 == 10'sd254 && rounded6[24]))
                    m_data <= {meta6.sign_bit, 8'hff, 23'b0};
                else m_data <= {meta6.sign_bit, final_exponent, rounded6[22:0]};
            end
        endcase
    end
endmodule
