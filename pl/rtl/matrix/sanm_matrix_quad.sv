// Four columns for one adjacent pair of rows. A local token follows A/B, M
// and P. DSP data stages run freely so the stream never gates a global data bus.
(* KEEP_HIERARCHY = "yes" *)
module sanm_matrix_quad (
    input  logic         clk,
    input  logic         cancel,
    input  logic         beat,
    input  logic         begin_digit,
    input  logic         end_digit,
    input  logic         first_digit,
    input  logic         last_digit,
    input  logic [15:0]  activations,
    input  logic [31:0]  weights,
    output logic         captured_digit,
    output logic         captured_first,
    output logic         captured_last,
    output logic [143:0] captured
);
    logic [15:0] activations_q;
    logic [31:0] weights_q;
    // Keep each four-DSP domain's enables physically separable after mapping.
    (* DONT_TOUCH = "yes" *) logic [3:0] valid_pipe;
    logic [2:0] start_pipe;
    (* DONT_TOUCH = "yes" *) logic [3:0] end_pipe;
    logic [3:0] first_pipe, last_pipe;
    wire [8:0] opmode = start_pipe[2] ? 9'b000000101 : 9'b000100101;
    wire capture_ce = valid_pipe[3] && end_pipe[3];

    always_ff @(posedge clk) begin
        activations_q <= activations;
        weights_q <= weights;
        if (cancel)
            valid_pipe <= '0;
        else
            valid_pipe <= {valid_pipe[2:0], beat};
        start_pipe <= {start_pipe[1:0], begin_digit};
        end_pipe <= {end_pipe[2:0], end_digit};
        first_pipe <= {first_pipe[2:0], first_digit};
        last_pipe <= {last_pipe[2:0], last_digit};
        captured_digit <= capture_ce && !cancel;
        if (capture_ce) begin
            captured_first <= first_pipe[3];
            captured_last <= last_pipe[3];
        end
    end

    // Unsigned 8x8 products share a signed-capable 27x18 multiplier by
    // prepending zeros and spacing the activation digits at radix 2^18.
    // Four 255*255 terms total 260100, below the carry into the other digit.
    for (genvar column = 0; column < 4; column++) begin : lanes
        wire [47:0] p;
        DSP48E2 #(
            .AREG(1), .BREG(1), .ACASCREG(1), .BCASCREG(1),
            .MREG(1), .PREG(1), .CREG(0), .DREG(0), .ADREG(0),
            .OPMODEREG(0), .ALUMODEREG(0), .INMODEREG(0),
            .CARRYINREG(0), .CARRYINSELREG(0),
            .AMULTSEL("A"), .BMULTSEL("B"), .USE_MULT("MULTIPLY"), .USE_SIMD("ONE48")
        ) multiply_pair (
            .CLK(clk), .A({4'b0, activations_q[15:8], 10'b0, activations_q[7:0]}),
            .B({10'b0, weights_q[8*column+:8]}), .C(48'b0), .D(27'b0),
            .ACIN(30'b0), .BCIN(18'b0), .PCIN(48'b0),
            .CARRYCASCIN(1'b0), .MULTSIGNIN(1'b0), .CARRYIN(1'b0), .CARRYINSEL(3'b0),
            .ALUMODE(4'b0), .INMODE(5'b0), .OPMODE(opmode),
            .CEA1(1'b1), .CEA2(1'b1), .CEB1(1'b1), .CEB2(1'b1), .CEM(1'b1), .CEP(valid_pipe[2]),
            .CEAD(1'b0), .CEALUMODE(1'b0), .CEC(1'b0), .CECARRYIN(1'b0),
            .CECTRL(1'b0), .CED(1'b0), .CEINMODE(1'b0),
            .RSTA(1'b0), .RSTB(1'b0), .RSTC(1'b0), .RSTD(1'b0), .RSTM(1'b0), .RSTP(1'b0),
            .RSTALLCARRYIN(1'b0), .RSTALUMODE(1'b0), .RSTCTRL(1'b0), .RSTINMODE(1'b0),
            .P(p)
        );
        always_ff @(posedge clk) begin
            if (capture_ce)
                captured[36*column+:36] <= p[35:0];
        end
    end
endmodule
