// Fully pipelined integer<->binary32 conversions, accepting one value per cycle.
// FP->integer uses nearest/even and signed saturation; NaN maps to zero.
module sanm_fp_convert #(
    parameter logic [2:0] OP_MASK = 3'b111   // bit 0 I2F, bit 1 F2I, bit 2 U2F
) (
    input logic clk, rst_n,
    input logic s_valid, output logic s_ready,
    input logic [3:0] s_op,
    input logic [31:0] s_a,
    output logic m_valid, input logic m_ready, output logic [31:0] m_data
);
    typedef struct packed {
        logic to_int, sign_bit;
        logic [31:0] magnitude;
        logic [7:0] exponent;
    } source_t;
    typedef struct packed {
        logic to_int, sign_bit, zero, fixed_result;
        logic [31:0] raw, exception;
        logic [4:0] distance;
        logic [7:0] exponent;
    } shift_t;
    typedef struct packed {
        logic to_int, sign_bit, zero, fixed_result;
        logic [31:0] retained, exception;
        logic round_up;
        logic [7:0] exponent;
    } rounding_t;
    source_t source;
    shift_t shifted;
    rounding_t round_pipe;
    logic [3:0] valid;
    logic advance;
    logic [4:0] leading;
    logic [31:0] normalized, shifted_right;
    logic guard_bit, sticky_bit;
    logic [31:0] rounded;

    function automatic logic [4:0] leading_zeros(input logic [31:0] v);
        logic [31:0] temp;
        logic [4:0] count;
        temp=v;
        count=0;
        if (temp[31:16]==0) begin count[4]=1; temp=temp << 16; end
        if (temp[31:24]==0) begin count[3]=1; temp=temp << 8; end
        if (temp[31:28]==0) begin count[2]=1; temp=temp << 4; end
        if (temp[31:30]==0) begin count[1]=1; temp=temp << 2; end
        count[0]=!temp[31];
        return count;
    endfunction

    assign advance=!valid[3] || m_ready;
    assign s_ready=advance;
    assign m_valid=valid[3];
    assign leading=leading_zeros(source.magnitude);
    // Reverse the input and output wires for left normalization, so both
    // conversion directions use the same five levels of right-shift muxes.
    function automatic logic [31:0] reverse(input logic [31:0] v);
        for (int i=0; i<32; i++) reverse[i]=v[31-i];
    endfunction
    logic [31:0] sh[6];
    logic [5:0] g, j;
    assign sh[0]=shifted.raw;
    assign g[0]=1'b0;
    assign j[0]=1'b0;
    for(genvar i=0;i<5;i++) begin : g_shift
        localparam int STEP=1<<(4-i);
        assign sh[i+1]=shifted.distance[4-i] ? sh[i] >> STEP : sh[i];
        assign g[i+1]=shifted.distance[4-i] ? sh[i][STEP-1] : g[i];
        if(STEP>1) begin
            assign j[i+1]=j[i] || (shifted.distance[4-i] && (g[i] || (|sh[i][STEP-2:0])));
        end else begin
            assign j[i+1]=j[i] || (shifted.distance[4-i] && g[i]);
        end
    end
    assign shifted_right=sh[5];
    assign normalized=reverse(sh[5]);
    assign guard_bit=g[5];
    assign sticky_bit=j[5];
    assign rounded=round_pipe.retained+{31'b0,round_pipe.round_up};

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            valid <= '0;
        end else if (advance) begin
            valid <= {valid[2:0],s_valid};
            source.to_int <= OP_MASK[1] && s_op==4'd7;
            source.sign_bit <= s_a[31] && (s_op==4'd7 || (OP_MASK[0] && s_op==4'd6));
            if (OP_MASK[1] && s_op==4'd7)
                source.magnitude <= {1'b1,s_a[22:0],8'b0};
            else
                source.magnitude <= (OP_MASK[0] && s_op==4'd6 && s_a[31]) ? -s_a : s_a;
            source.exponent <= s_a[30:23];

            shifted.sign_bit <= source.sign_bit;
            shifted.to_int <= source.to_int;
            shifted.raw <= source.to_int ? source.magnitude : reverse(source.magnitude);
            shifted.zero <= source.magnitude==0;
            shifted.exponent <= 8'd158 - {3'b0,leading};
            shifted.distance <= leading;
            shifted.fixed_result <= 1'b0;
            shifted.exception <= '0;
            if (OP_MASK[1] && source.to_int) begin
                shifted.distance <= 5'd30 - source.exponent[4:0];  // (158-E) mod 32
                if (source.exponent>=8'd158) begin
                    shifted.fixed_result <= 1'b1;
                    if ((&source.exponent) && |source.magnitude[30:8])
                        shifted.exception <= 32'b0;
                    else
                        shifted.exception <= source.sign_bit ? 32'h80000000 : 32'h7fffffff;
                end else if (source.exponent<=8'd126) begin
                    shifted.fixed_result <= 1'b1;
                    if (source.exponent==8'd126 && |source.magnitude[30:8])
                        shifted.exception <= source.sign_bit ? 32'hffffffff : 32'h00000001;
                end
            end

            round_pipe.to_int <= shifted.to_int;
            round_pipe.sign_bit <= shifted.sign_bit;
            round_pipe.exponent <= shifted.exponent;
            round_pipe.zero <= shifted.zero;
            round_pipe.fixed_result <= shifted.fixed_result;
            round_pipe.exception <= shifted.exception;
            if (OP_MASK[1] && shifted.to_int) begin
                round_pipe.retained <= shifted_right;
                round_pipe.round_up <= guard_bit && (sticky_bit || shifted_right[0]);
            end else begin
                round_pipe.retained <= {8'b0,normalized[31:8]};
                round_pipe.round_up <= normalized[7] && (normalized[8] || |normalized[6:0]);
            end

            if (OP_MASK[1] && round_pipe.fixed_result)
                m_data <= round_pipe.exception;
            else if (OP_MASK[1] && round_pipe.to_int)
                m_data <= round_pipe.sign_bit ? -rounded : rounded;
            else if (round_pipe.zero)
                m_data <= '0;
            else
                m_data <= {round_pipe.sign_bit, round_pipe.exponent + {7'b0,rounded[24]},rounded[22:0]};
        end
    end
endmodule
