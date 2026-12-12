// All offsets are bytes. Parameter words use the frozen PS packing, including
// its four floating-point representations of integral weight zero points.
module sanm_native_addresses (
    input  logic clk,
    input  logic [11:0][31:0] job,
    input  logic [9:0][31:0] scalars,
    input  logic [3:0] phase,
    output logic [1:0] dense_stage,
    output logic [31:0] weight_base, sum_base, bias_base,
    output logic [31:0] weight_scale,
    output logic [7:0] weight_zero,
    output logic [31:0] attention_projection, filtered, taps_base,
    output logic [31:0] norm_gamma, norm_beta, norm_eps
);
    logic [31:0] norm1_gamma, norm1_beta, norm2_gamma, norm2_beta;
    logic [3:0][31:0] weight_sets, sum_sets, bias_sets;
    logic [3:0][7:0] wz;
    logic [31:0] param_bias0;
    logic entry_layer;
    assign entry_layer = job[11] == 32'd560;
    // Split the base selection from stage dispatch. Seven logical traffic
    // ports remain independent of the clock paths which select these offsets.
    always_ff @(posedge clk) begin
        norm1_gamma <= job[4] + 40;
        norm1_beta <= job[4] + (entry_layer ? 2280 : 2088);
        norm2_gamma <= job[4] + (entry_layer ? 4520 : 4136);
        norm2_beta <= job[4] + (entry_layer ? 6568 : 6184);
        param_bias0 <= job[4] + (entry_layer ? 8616 : 8232);
        taps_base <= param_bias0 + 18432;
        attention_projection <= job[8] + 32'h00120000;
        filtered <= job[6] + 32'h00060000;
        weight_sets[0] <= job[2];
        weight_sets[1] <= job[2] + (entry_layer ? 860160 : 786432);
        weight_sets[2] <= job[2] + (entry_layer ? 1122304 : 1048576);
        weight_sets[3] <= job[2] + (entry_layer ? 2170880 : 2097152);
        sum_sets[0] <= job[3];
        sum_sets[1] <= job[3] + 6144;
        sum_sets[2] <= job[3] + 8192;
        sum_sets[3] <= job[3] + 16384;
        bias_sets[0] <= param_bias0;
        bias_sets[1] <= param_bias0 + 6144;
        bias_sets[2] <= param_bias0 + 8192;
        bias_sets[3] <= param_bias0 + 16384;
        for (int i=0; i<4; i++) begin
            logic [7:0] exponent, significand;
            exponent = scalars[i+4][30:23];
            significand = {1'b1,scalars[i+4][22:16]};
            wz[i] <= exponent >= 127 && exponent <= 134 ?
                     significand >> (8'd134-exponent) : 8'd0;
        end
    end
    always_comb begin
        case (phase)
            3: dense_stage = 1;
            5: dense_stage = 2;
            6: dense_stage = 3;
            default: dense_stage = 0;
        endcase
        weight_base = weight_sets[dense_stage];
        sum_base = sum_sets[dense_stage];
        bias_base = bias_sets[dense_stage];
        weight_scale = scalars[dense_stage];
        weight_zero = wz[dense_stage];
        norm_gamma = phase == 4 ? norm2_gamma : norm1_gamma;
        norm_beta = phase == 4 ? norm2_beta : norm1_beta;
        norm_eps = phase == 4 ? scalars[9] : scalars[8];
    end
endmodule
