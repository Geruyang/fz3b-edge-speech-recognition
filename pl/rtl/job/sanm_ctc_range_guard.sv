`timescale 1ns/1ps
// All three buffers must lie wholly within the FZ3B low 1 GiB aperture.
// Sizes and exclusive ends are expressed in 16-byte AXI beats. The source
// job register is held for this request by the original layer scheduler.
module sanm_ctc_range_guard (
    input logic clk, rst_n, start,
    input logic [11:0][31:0] job,
    output logic done, accepted
);
    typedef enum logic [2:0] {Idle, Shape, Lengths, Select, Sum, Compare, Report} state_t;
    state_t state;
    logic [1:0] region;
    wire [25:0] base0 = job[0][29:4];
    wire [25:0] base1 = job[1][29:4];
    wire [25:0] base2 = job[2][29:4];
    logic [10:0] tiles;
    logic [20:0] bank_beats;
    logic [25:0] first, other_a, other_b;
    logic [20:0] count;
    logic [26:0] limit_beat;
    logic a_above, b_above;

    assign done = state == Report;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state <= Idle;
            accepted <= 1'b0;
            region <= 2'd0;
        end else begin
            case (state)
                Idle: if (start) begin
                    accepted <= 1'b0;
                    region <= 2'd0;
                    state <= Shape;
                end
                Shape: begin
                    tiles <= 11'(({1'b0, job[10][14:0]} + 16'd15) >> 4);
                    if ((job[9] < 1) || (job[9] > 192) || (job[10] < 1) || (job[10] > 25055)
                        || job[0][31:30] != 0 || job[1][31:30] != 0 || job[2][31:30] != 0
                        || job[0][3:0] != 0 || job[1][3:0] != 0 || job[2][3:0] != 0
                        || job[3][31] || (job[3][30:23] == 0) || (&job[3][30:23])
                        || job[4][31:16] != 0 || (|job[8:5]))
                        state <= Report;
                    else state <= Lengths;
                end
                Lengths: begin
                    // 512 weight beats plus eight bias/column-sum beats per tile.
                    bank_beats <= {1'b0,tiles,9'b0} + {7'b0,tiles,3'b0};
                    state <= Select;
                end
                Select: begin
                    case (region)
                        0: begin
                            first <= base0; other_a <= base1; other_b <= base2;
                            count <= {8'd0,job[9][7:0],5'b0};
                        end
                        1: begin
                            first <= base1; other_a <= base0; other_b <= base2;
                            count <= 21'(({1'b0,job[9][7:0]} + 9'd3) >> 2);
                        end
                        default: begin
                            first <= base2; other_a <= base0; other_b <= base1;
                            count <= bank_beats;
                        end
                    endcase
                    state <= Sum;
                end
                Sum: begin
                    limit_beat <= {1'b0,first} + 27'(count);
                    a_above <= other_a >= first;
                    b_above <= other_b >= first;
                    state <= Compare;
                end
                Compare: begin
                    if (limit_beat > 27'h4000000 ||
                        (a_above && {1'b0,other_a} < limit_beat) ||
                        (b_above && {1'b0,other_b} < limit_beat))
                        state <= Report;
                    else if (region == 2) begin
                        accepted <= 1'b1;
                        state <= Report;
                    end else begin
                        region <= region + 1'b1;
                        state <= Select;
                    end
                end
                Report: state <= Idle;
                default: state <= Idle;
            endcase
        end
    end
endmodule
