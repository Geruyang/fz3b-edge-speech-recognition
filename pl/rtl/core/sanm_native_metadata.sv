// The ten scalar parameter words precede the gamma/beta and dense biases.
// The two final extrema are in their original externally visible ABI slot.
module sanm_native_metadata (
    input logic clk, rst_n,
    input logic cfg_valid, cfg_store,
    output logic cfg_ready,
    input logic [31:0] param_base, workspace_base, final_min, final_max,
    output logic [9:0][31:0] scalars,
    output logic done_valid, done_error,
    input logic done_ready,
    `include "actor_mem_ports.svh"
);
    localparam int PARAMS = 2, WORKSPACE = 3;
    typedef enum logic [2:0] {IDLE, RD_CMD, RD_DATA, WR_CMD, WR_DATA, DONE} state_t;
    state_t state;
    logic [3:0] n;
    logic malformed, error_result;
    wire read_transfer = rd_valid[PARAMS] && rd_ready[PARAMS];
    wire write_transfer = wr_valid[WORKSPACE] && wr_ready[WORKSPACE];
    wire bad_read = read_transfer && (rd_error[PARAMS] || n >= 10 ||
                                      (rd_last[PARAMS] != (n == 9)));
    assign cfg_ready = state == IDLE;
    assign done_valid = state == DONE;
    assign done_error = error_result;

    always_comb begin
        rd_cmd_valid = '0;
        rd_addr = '0;
        rd_beats = '0;
        rd_ready = '0;
        rd_done_ready = '0;
        wr_cmd_valid = '0;
        wr_addr = '0;
        wr_beats = '0;
        wr_valid = '0;
        wr_data = '0;
        wr_strb = '0;
        wr_last = '0;
        wr_done_ready = '0;
        rd_cmd_valid[PARAMS] = state == RD_CMD;
        rd_addr[PARAMS] = param_base;
        rd_beats[PARAMS] = 16'd10;
        rd_ready[PARAMS] = state == RD_DATA;
        rd_done_ready[PARAMS] = state == RD_DATA;
        wr_cmd_valid[WORKSPACE] = state == WR_CMD;
        wr_addr[WORKSPACE] = workspace_base + 32'h002ffff8;
        wr_beats[WORKSPACE] = 16'd2;
        wr_valid[WORKSPACE] = state == WR_DATA && n < 2;
        wr_data[WORKSPACE][31:0] = n == 0 ? final_min : final_max;
        wr_strb[WORKSPACE] = 16'h000f;
        wr_last[WORKSPACE] = n == 1;
        wr_done_ready[WORKSPACE] = state == WR_DATA;
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state <= IDLE;
            n <= '0;
            malformed <= 1'b0;
            error_result <= 1'b0;
        end else begin
            case (state)
                IDLE: if (cfg_valid) begin
                    n <= '0;
                    malformed <= 1'b0;
                    error_result <= 1'b0;
                    state <= cfg_store ? WR_CMD : RD_CMD;
                end
                RD_CMD: if (rd_cmd_ready[PARAMS]) state <= RD_DATA;
                RD_DATA: begin
                    if (read_transfer) begin
                        if (n < 10) scalars[n] <= rd_data[PARAMS][31:0];
                        if (n < 11) n <= n + 1'b1;
                        if (bad_read) malformed <= 1'b1;
                    end
                    if (rd_done_valid[PARAMS]) begin
                        error_result <= rd_done_error[PARAMS] || malformed || bad_read ||
                                        (n + {3'b0,read_transfer} != 10);
                        state <= DONE;
                    end
                end
                WR_CMD: if (wr_cmd_ready[WORKSPACE]) state <= WR_DATA;
                WR_DATA: begin
                    if (write_transfer) n <= n + 1'b1;
                    if (wr_done_valid[WORKSPACE]) begin
                        error_result <= wr_done_error[WORKSPACE] ||
                                        (n + {3'b0,write_transfer} != 2);
                        state <= DONE;
                    end
                end
                DONE: if (done_ready) state <= IDLE;
                default: begin error_result <= 1'b1; state <= DONE; end
            endcase
        end
    end
endmodule
