// Observe the exact four FP32 words accepted by the Q/K/V writer each cycle.
// Each lane has its own accumulator, followed by two registered comparisons.
module sanm_qkv_write_extrema (
    input logic clk, rst_n, clear, accepted,
    input logic [127:0] words,
    output logic empty,
    output logic [31:0] absolute_max
);
    logic [3:0][30:0] lane_max;
    logic [1:0][30:0] pair_max;
    logic [1:0] pending;

    function automatic logic [30:0] larger(input logic [30:0] a, b);
        return a > b ? a : b;
    endfunction

    assign empty = pending == 0;
    always_ff @(posedge clk) begin
        if (!rst_n || clear) begin
            pending <= '0;
            lane_max <= '0;
            pair_max <= '0;
            absolute_max <= '0;
        end else begin
            pending <= {pending[0], accepted};
            if (accepted) begin
                for (int lane = 0; lane < 4; lane++)
                    lane_max[lane] <= larger(lane_max[lane], words[32*lane +: 31]);
            end
            if (pending[0]) begin
                pair_max[0] <= larger(lane_max[0], lane_max[1]);
                pair_max[1] <= larger(lane_max[2], lane_max[3]);
            end
            if (pending[1])
                absolute_max <= {1'b0, larger(pair_max[0], pair_max[1])};
        end
    end
endmodule
