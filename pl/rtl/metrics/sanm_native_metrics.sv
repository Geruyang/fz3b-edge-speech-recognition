// Per-job observation, clocked with the SANM engine. Ports 2/3 transfer four
// bytes per beat. The other five transfer sixteen. The trace writes are sent
// after the measured interval and therefore never count themselves.
module sanm_native_metrics #(
    parameter int VARIANT = 0
) (
    input logic clk, rst_n, job_start,
    input logic [31:0] workspace_base,
    input logic [7:0] rows, valid_rows,
    input logic [9:0] input_width,
    input logic [3:0] phase, actor_active, actor_progress,
    input logic matrix_issue,
    input logic [8:0] matrix_used,
    input logic [6:0] observed_rd_fire, observed_wr_fire,
    input logic [6:0] observed_rd_stall, observed_wr_stall,
    input logic observed_cmd_stall, observed_rd_wait,
    input logic flush_valid,
    output logic flush_ready,
    output logic done_valid,
    input logic done_ready,
    output logic done_error,
    `include "actor_mem_ports.svh"
);
    localparam logic [31:0] MAGIC = 32'h3150_4d53;
    localparam logic [31:0] SLOT_BYTES = (884736 - 64) * 4;
    localparam int WORK_PORT = 3;
    typedef enum logic [2:0] {IDLE, MEASURE, FLUSH, COMMAND, DATA, RESPONSE, COMPLETE} state_t;
    state_t state;
    logic [31:0] address_q, ordinal, geometry;
    logic [4:0] word_index;
    logic [31:0] payload;
    logic [31:0] clocks, phase_clocks[8], actor_clocks[4];
    logic [31:0] useful, parallel_useful, issues, macs, read_cycles, write_cycles;
    logic [31:0] read_bytes, write_bytes, overlap_math_io, read_stalls, write_stalls;
    logic [31:0] read_wait, command_stalls, matrix_io;
    logic sample_q;
    logic [2:0] phase_q;
    logic [3:0] active_q;
    logic progress_q, parallel_q, issue_q, read_q, write_q;
    logic rd_stall_q, wr_stall_q, cmd_stall_q, rd_wait_q;
    logic [8:0] used_q;
    logic [6:0] rbytes_q, wbytes_q;

    function automatic logic [6:0] bytes_this_clock(input logic [6:0] fire);
        logic [2:0] wide;
        logic [1:0] narrow;
        wide = {2'b0,fire[0]} + {2'b0,fire[1]} + {2'b0,fire[4]}
             + {2'b0,fire[5]} + {2'b0,fire[6]};
        narrow = {1'b0,fire[2]} + {1'b0,fire[3]};
        return {wide,4'b0} + {3'b0,narrow,2'b0};
    endfunction

    // Register all long observation wires before their adders. No sampling
    // result participates in arithmetic issue, DDR grants, or backpressure.
    always_ff @(posedge clk) begin
        sample_q <= rst_n && !job_start && state == MEASURE && phase < 8;
        phase_q <= phase[2:0];
        active_q <= actor_active;
        progress_q <= |actor_progress;
        parallel_q <= (|(actor_progress[1:0]) && |(actor_progress[3:2])) ||
                      (&actor_progress[1:0]) || (&actor_progress[3:2]);
        issue_q <= matrix_issue;
        used_q <= matrix_used;
        read_q <= |observed_rd_fire;
        write_q <= |observed_wr_fire;
        rbytes_q <= bytes_this_clock(observed_rd_fire);
        wbytes_q <= bytes_this_clock(observed_wr_fire);
        rd_stall_q <= |observed_rd_stall;
        wr_stall_q <= |observed_wr_stall;
        cmd_stall_q <= observed_cmd_stall;
        rd_wait_q <= observed_rd_wait;
    end

    always_ff @(posedge clk) begin
        if (job_start) begin
            clocks <= '0;
            for (int i=0; i<8; i++) phase_clocks[i] <= '0;
            for (int i=0; i<4; i++) actor_clocks[i] <= '0;
            useful <= '0; parallel_useful <= '0; issues <= '0; macs <= '0;
            read_cycles <= '0; write_cycles <= '0; read_bytes <= '0; write_bytes <= '0;
            overlap_math_io <= '0; read_stalls <= '0; write_stalls <= '0;
            read_wait <= '0; command_stalls <= '0; matrix_io <= '0;
        end else if (sample_q) begin
            clocks <= clocks + 1'b1;
            for (int i=0; i<8; i++)
                if (phase_q == 3'(i)) phase_clocks[i] <= phase_clocks[i] + 1'b1;
            for (int i=0; i<4; i++)
                if (active_q[i]) actor_clocks[i] <= actor_clocks[i] + 1'b1;
            if (progress_q) useful <= useful + 1'b1;
            if (parallel_q) parallel_useful <= parallel_useful + 1'b1;
            if (issue_q) begin
                issues <= issues + 1'b1;
                macs <= macs + {23'b0,used_q};
            end
            if (read_q) begin
                read_cycles <= read_cycles + 1'b1;
                read_bytes <= read_bytes + {25'b0,rbytes_q};
            end
            if (write_q) begin
                write_cycles <= write_cycles + 1'b1;
                write_bytes <= write_bytes + {25'b0,wbytes_q};
            end
            if (progress_q && (read_q || write_q)) overlap_math_io <= overlap_math_io + 1'b1;
            if (rd_stall_q) read_stalls <= read_stalls + 1'b1;
            if (wr_stall_q) write_stalls <= write_stalls + 1'b1;
            if (rd_wait_q) read_wait <= read_wait + 1'b1;
            if (cmd_stall_q) command_stalls <= command_stalls + 1'b1;
            if (issue_q && (read_q || write_q)) matrix_io <= matrix_io + 1'b1;
        end
    end

    function automatic logic [31:0] snapshot(input logic [4:0] n);
        unique case (n)
            0: return MAGIC;
            1: return {16'd1,8'(VARIANT),8'd32};
            2: return ordinal;
            3: return geometry;
            4: return clocks;
            5,6,7,8,9,10,11,12: return phase_clocks[3'(n-5'd5)];
            13,14,15,16: return actor_clocks[2'(n-5'd13)];
            17: return useful;
            18: return parallel_useful;
            19: return issues;
            20: return macs;
            21: return read_cycles;
            22: return write_cycles;
            23: return read_bytes;
            24: return write_bytes;
            25: return overlap_math_io;
            26: return read_stalls;
            27: return write_stalls;
            28: return read_wait;
            29: return command_stalls;
            30: return matrix_io;
            31: return ~MAGIC;
            default: return 32'b0;
        endcase
    endfunction

    always_comb begin
        rd_cmd_valid='0; rd_addr='0; rd_beats='0; rd_ready='0; rd_done_ready='0;
        wr_cmd_valid='0; wr_addr='0; wr_beats='0; wr_valid='0; wr_data='0;
        wr_strb='0; wr_last='0; wr_done_ready='0;
        flush_ready = state == MEASURE;
        done_valid = state == COMPLETE;
        wr_cmd_valid[WORK_PORT] = state == COMMAND;
        wr_addr[WORK_PORT] = address_q;
        wr_beats[WORK_PORT] = 16'd32;
        wr_valid[WORK_PORT] = state == DATA;
        wr_data[WORK_PORT][31:0] = payload;
        wr_strb[WORK_PORT] = 16'h000f;
        wr_last[WORK_PORT] = word_index == 5'd31;
        wr_done_ready[WORK_PORT] = state == RESPONSE ||
                                  (state == DATA && wr_done_error[WORK_PORT]);
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state <= IDLE;
            ordinal <= '0;
            done_error <= 1'b0;
        end else if (job_start) begin
            state <= MEASURE;
            ordinal <= ordinal + 1'b1;
            geometry <= {6'b0,input_width,valid_rows,rows};
            address_q <= workspace_base + SLOT_BYTES;
            done_error <= 1'b0;
        end else begin
            unique case (state)
                MEASURE: if (flush_valid) state <= FLUSH;
                FLUSH: begin
                    word_index <= '0;
                    payload <= MAGIC;
                    state <= COMMAND;
                end
                COMMAND: if (wr_cmd_ready[WORK_PORT]) state <= DATA;
                DATA: if (wr_done_valid[WORK_PORT] && wr_done_error[WORK_PORT]) begin
                    done_error <= 1'b1;
                    state <= COMPLETE;
                end else if (wr_ready[WORK_PORT]) begin
                    if (word_index == 5'd31) state <= RESPONSE;
                    else begin
                        word_index <= word_index + 1'b1;
                        payload <= snapshot(word_index + 1'b1);
                    end
                end
                RESPONSE: if (wr_done_valid[WORK_PORT]) begin
                    done_error <= wr_done_error[WORK_PORT];
                    state <= COMPLETE;
                end
                COMPLETE: if (done_ready) state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
