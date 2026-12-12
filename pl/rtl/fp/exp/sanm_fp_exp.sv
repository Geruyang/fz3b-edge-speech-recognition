// Binary32 exp with Q26 range reduction, reconstructed from the mathematical
// decomposition exp(x) = 2^k * exp(A) * exp(z). All datapath stages sustain
// one input per enabled clock. Synchronous reset discards all in-flight work.
module sanm_fp_exp (
    input  logic clk, rst_n,
    input  logic s_valid,
    output logic s_ready,
    input  logic [31:0] s_a,
    output logic m_valid,
    input  logic m_ready,
    output logic [31:0] m_data
);
    localparam logic [28:0] LN2_Q29 = 29'h162e42ff;
    typedef enum logic [2:0] {NORMAL, ZERO, ONE, INF, NAN_RESULT} class_t;
    class_t kind [0:10];
    logic [11:0] valid;
    (* max_fanout = 64 *) logic advance;
    assign advance = !valid[11] || m_ready;
    assign s_ready = rst_n && advance;
    assign m_valid = valid[11];

    function automatic class_t classify(input logic [31:0] a);
        if (a[30:23] == 8'hff && |a[22:0]) return NAN_RESULT;
        if (a[31] && a[30:0] >= 31'h42aeac50) return ZERO;
        if (!a[31] && a[30:0] >= 31'h42b17218) return INF;
        if (a[30:0] < 31'h32800000) return ONE;
        return NORMAL;
    endfunction

    logic [23:0] mant0;
    logic [7:0] shift0;
    logic [5:0] negative;
    logic [32:0] magnitude1;
    logic [25:0] mag2, mag3, mag4, delta5, y6;
    logic [7:0] k_abs2;
    logic [8:0] exponent [3:10];
    // Only the low 29 bits of k*ln2 are needed. The high 3-bit term and
    // low 26-bit term let the wide constant product fit a single DSP.
    (* use_dsp = "yes" *) logic [28:0] const_lo3;
    logic [2:0] const_hi3;
    logic [28:0] log_product4;
    logic inc_negative5, dec_positive5;
    logic [26:0] exp_a7, exp_a8;
    logic exp_zero7, exp_zero8;
    logic [16:0] z_term7;
    (* use_dsp = "no" *) logic [11:0] z_square6;
    (* use_dsp = "yes" *) logic [33:0] fine_product8;
    logic [26:0] p9;
    logic [24:0] significand10;
    logic lower10;
    logic [8:0] packed_exponent;

    sanm_exp_tables u_tables (
        .clk(clk), .advance(advance),
        .range_address(magnitude1[32:23]), .exp_address(y6[25:16]),
        .k_abs(k_abs2), .exp_a(exp_a7)
    );
    assign z_square6 = y6[15:10] * y6[15:10];
    assign packed_exponent = exponent[10] + 9'd127 - 9'(lower10) + 9'(significand10[24]);

    always_ff @(posedge clk) begin
        if (!rst_n) valid <= '0;
        else if (advance) valid <= {valid[10:0],s_valid};
    end

    // Registers outside valid contain only payload and have no reset net.
    always_ff @(posedge clk) if (advance) begin
        kind[0] <= classify(s_a);
        for (int i=1; i<=10; i++) kind[i] <= kind[i-1];
        negative <= {negative[4:0],s_a[31]};
        mant0 <= {1'b1,s_a[22:0]};
        shift0 <= 8'd133 - s_a[30:23];
        magnitude1 <= {mant0,9'b0} >> shift0;
        mag2 <= magnitude1[25:0];
        mag3 <= mag2;
        mag4 <= mag3;
        exponent[3] <= negative[2] ? (~{1'b0,k_abs2}+9'd1) : {1'b0,k_abs2};
        for (int i=4; i<=10; i++) exponent[i] <= exponent[i-1];
        const_lo3 <= k_abs2 * LN2_Q29[25:0];
        const_hi3 <= k_abs2[2:0] * LN2_Q29[28:26];
        log_product4 <= {const_hi3+const_lo3[28:26],const_lo3[25:0]};
        delta5 <= mag4 - log_product4[28:3];
        inc_negative5 <= log_product4[2:0] > 3'd2;
        dec_positive5 <= log_product4[2:0] >= 3'd6;
        // Y is known to be strictly inside [-0.5,0.5). Taking its low bits
        // is exact even when x and k*ln2 nearly cancel at large magnitude.
        y6 <= negative[5] ? ((~delta5)+26'd1+26'(inc_negative5)) :
                             (delta5-26'd1-26'(dec_positive5));
        exp_zero7 <= y6[25:16] == 0;
        z_term7 <= 17'(y6[15:0]) + 17'(z_square6[11:7]) + 17'(|y6[15:10]);
        exp_a8 <= exp_a7;
        exp_zero8 <= exp_zero7;
        fine_product8 <= exp_a7[26:10] * z_term7;
        p9 <= exp_a8 + 27'(!exp_zero8) + 27'(fine_product8[33:16]);
        lower10 <= !p9[26];
        if (p9[26])
            significand10 <= {1'b0,p9[26:3]} + 25'(p9[2] && ((|p9[1:0]) || p9[3]));
        else
            significand10 <= p9[26:2] + 25'(p9[1] && (p9[0] || p9[2]));
        unique case (kind[10])
            NORMAL: m_data <= {1'b0,packed_exponent[7:0],significand10[22:0]};
            ZERO: m_data <= 32'h00000000;
            ONE: m_data <= 32'h3f800000;
            INF: m_data <= 32'h7f800000;
            default: m_data <= 32'h7fc00000;
        endcase
    end
endmodule
