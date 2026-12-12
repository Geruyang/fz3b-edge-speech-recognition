`timescale 1ns/1ps
// One CTC job owns the shared page, matrix and FP restore path. The native
// DMA fabric translates every logical transfer into bounded AXI bursts.
module sanm_ctc_job(
    input logic clk, rst_n, start,
    input logic [7:0] rows, activation_zero, weight_zero,
    input logic [14:0] classes,
    input logic [31:0] scale, activation_base, weight_base, result_base,
    output logic busy, done_valid, failed,
    input logic done_ready,
    `include "ctc_job_ports.svh"
    `include "actor_mem_ports.svh"
);
    typedef enum logic [3:0] {Idle, BeginFill, ReadInput, WaitInput, Launch,
        Run, WriteCmd, Gather, SendBeat, WaitWrite, AbortDrain, Done} state_t;
    state_t state;
    logic [7:0] rows_q, az_q, wz_q;
    logic [14:0] classes_q;
    logic [31:0] scale_q, input_q, weight_q, result_q;
    logic error_latched, score_complete;
    logic [1:0] read_pending;
    logic write_pending;
    logic [5:0] write_left;
    logic [1:0] pack_lane;
    logic [127:0] packed_ids;
    logic [15:0] packed_strb;
    logic core_fault, core_complete, restore_flush;
    logic core_cmd, core_cmd_ready, core_ready;
    logic [23:0] core_offset;
    logic [7:0] core_m1;
    logic last_held;
    logic [127:0] last_word;
    logic winner_valid;
    logic [7:0] winner_row;
    logic [14:0] winner_class;
    wire winner_ready = state == Gather;
    wire is_last_row = winner_row == rows_q - 1'b1;
    wire bad_read_data = |(rd_valid[1:0] & rd_ready[1:0] & rd_error[1:0]);
    wire bad_read_done = |(rd_done_valid[1:0] & rd_done_ready[1:0] & rd_done_error[1:0]);
    wire bad_write_done = wr_done_valid[0] && wr_done_ready[0] && wr_done_error[0];

    assign busy = state != Idle;
    assign done_valid = state == Done;
    assign failed = error_latched;
    assign ctc_owner = state != Idle;
    assign ctc_flush = restore_flush || state == AbortDrain || (state == Done && failed);
    assign ctc_rows = rows_q;
    assign ctc_begin_fill = state == BeginFill;
    assign ctc_beat_valid = state == WaitInput && rd_valid[0] && !rd_error[0];
    assign ctc_beat_data = rd_data[0];
    assign ctc_beat_last = rd_last[0];

    // Hold the last weight word until the logical read receipt confirms it.
    // The scheduler may only publish a newly filled bank after that edge.
    wire confirmed_last = last_held && rd_done_valid[1] && !rd_done_error[1];
    assign core_cmd_ready = state == Run && rd_cmd_ready[1];
    sanm_ctc_compute compute (
        .clk, .rst(!rst_n || state == Idle || state == AbortDrain), .submit(state==Launch),
        .rows(rows_q), .classes(classes_q), .activation_zero(az_q), .weight_zero(wz_q), .scale(scale_q),
        .failed(core_fault), .complete(core_complete),
        .read_cmd(core_cmd), .read_ready(core_cmd_ready), .byte_offset(core_offset), .read_len_m1(core_m1),
        .rd_valid(state==Run && ((rd_valid[1] && !rd_last[1] && !last_held) || confirmed_last)),
        .rd_data(confirmed_last ? last_word : rd_data[1]), .rd_last(confirmed_last),
        .rd_error(1'b0), .rd_ready(core_ready),
        .tile_valid(ctc_tile_valid), .tile_ready(ctc_tile_ready), .tile_id(ctc_tile_id),
        .row_group(ctc_row_group), .row_mask(ctc_row_mask), .col_mask(ctc_col_mask),
        .weight_re(ctc_weight_re), .weight_addr(ctc_weight_addr), .weight_data(ctc_weight_data),
        .phase_valid(ctc_phase_valid), .phase_last(ctc_phase_last), .phase_ready(ctc_phase_ready),
        .phase_row(ctc_phase_row), .phase_mask(ctc_phase_mask), .phase_sums(ctc_phase_sums),
        .phase_dots(ctc_phase_dots), .ctc_flush(restore_flush),
        .ctc_s_valid, .ctc_s_ready, .ctc_dots, .ctc_correction, .ctc_bias, .ctc_row_sum,
        .ctc_weight_zero, .ctc_product_scale, .ctc_s_tag, .ctc_m_valid, .ctc_m_ready, .ctc_m_data, .ctc_m_tag,
        .winner_valid, .winner_ready, .winner_row, .winner_class, .winner_bits(),
        .audit_valid(), .audit_row(), .audit_class(), .audit_bits(), .occupancy()
    );

    always_comb begin
        rd_cmd_valid='0; rd_addr='0; rd_beats='0; rd_ready='0; rd_done_ready='0;
        wr_cmd_valid='0; wr_addr='0; wr_beats='0; wr_valid='0; wr_data='0;
        wr_strb='0; wr_last='0; wr_done_ready='0;
        rd_cmd_valid[0] = state == ReadInput;
        rd_addr[0] = input_q;
        rd_beats[0] = {3'd0,rows_q,5'd0};
        rd_cmd_valid[1] = state == Run && core_cmd;
        rd_addr[1] = weight_q + {8'b0,core_offset};
        rd_beats[1] = {8'b0,core_m1} + 16'd1;
        rd_ready[0] = (state==WaitInput && (ctc_beat_ready || rd_error[0])) || state==AbortDrain;
        rd_ready[1] = (state==Run && !last_held && core_ready) || state==AbortDrain;
        rd_done_ready[0] = state==WaitInput || state==AbortDrain;
        rd_done_ready[1] = state==AbortDrain ||
            (state==Run && (rd_done_error[1] || (last_held && core_ready)));
        wr_cmd_valid[0] = state == WriteCmd;
        wr_addr[0] = result_q;
        wr_beats[0] = {10'd0,write_left};
        wr_valid[0] = state==SendBeat || (state==AbortDrain && write_pending && write_left!=0);
        wr_data[0] = packed_ids;
        wr_strb[0] = state==AbortDrain ? 16'd0 : packed_strb;
        wr_last[0] = write_left==1;
        wr_done_ready[0] = write_pending;
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state<=Idle; error_latched<=0; read_pending<='0; write_pending<=0;
            last_held<=0; score_complete<=0; write_left<=0; pack_lane<=0;
            packed_strb<=0; packed_ids<=0;
        end else begin
            for(int p=0;p<2;p++) begin
                if(rd_cmd_valid[p] && rd_cmd_ready[p]) read_pending[p]<=1;
                if(rd_done_valid[p] && rd_done_ready[p]) read_pending[p]<=0;
            end
            if(wr_cmd_valid[0] && wr_cmd_ready[0]) write_pending<=1;
            if(wr_done_valid[0] && wr_done_ready[0]) write_pending<=0;
            if(wr_valid[0] && wr_ready[0]) write_left<=write_left-1'b1;
            if(rd_valid[1] && rd_ready[1] && rd_last[1]) begin
                last_word<=rd_data[1]; last_held<=1;
            end
            if(rd_done_valid[1] && rd_done_ready[1]) last_held<=0;
            if(core_complete) score_complete<=1;
            case(state)
                Idle: if(start) begin
                    rows_q<=rows; az_q<=activation_zero; wz_q<=weight_zero;
                    classes_q<=classes; scale_q<=scale; input_q<=activation_base;
                    weight_q<=weight_base; result_q<=result_base;
                    score_complete<=0; last_held<=0; error_latched<=0;
                    write_left<=rows[7:2] + 6'(|rows[1:0]); pack_lane<=0;
                    packed_strb<='0;
                    if(rows==0 || rows>192 || classes==0 || classes>25055 ||
                       (|activation_base[3:0]) || (|weight_base[3:0]) || (|result_base[3:0])) begin
                        error_latched<=1; state<=Done;
                    end else state<=BeginFill;
                end
                BeginFill: state<=ReadInput;
                ReadInput: if(rd_cmd_ready[0]) state<=WaitInput;
                WaitInput: if(ctc_loaded && !read_pending[0]) state<=Launch;
                Launch: state<=Run;
                Run: if(winner_valid) state<=WriteCmd;
                WriteCmd: if(wr_cmd_ready[0]) state<=Gather;
                Gather: if(winner_valid) begin
                    packed_ids[32*pack_lane+:32] <= {17'b0,winner_class};
                    packed_strb[4*pack_lane+:4] <= 4'hf;
                    pack_lane <= pack_lane+1'b1;
                    if(pack_lane==3 || is_last_row) state<=SendBeat;
                end
                SendBeat: if(wr_ready[0]) begin
                    packed_strb<='0;
                    state<=write_left==1 ? WaitWrite : Gather;
                end
                WaitWrite: if(score_complete && !write_pending) state<=Done;
                AbortDrain: if(read_pending==0 && !write_pending) state<=Done;
                Done: if(done_ready) state<=Idle;
                default: begin error_latched<=1; state<=AbortDrain; end
            endcase
            if(state!=Idle && state!=AbortDrain && state!=Done &&
                (ctc_page_fault || core_fault || bad_read_data || bad_read_done || bad_write_done)) begin
                error_latched<=1; state<=AbortDrain;
            end
        end
    end
endmodule
