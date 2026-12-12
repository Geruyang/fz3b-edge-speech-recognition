// Connect each actor to exactly one slot of the static read/write fabric.
`define SANM_ACTOR_MEMORY(IDX) \
    .rd_cmd_valid(a_rd_cmd_valid[IDX]), \
    .rd_cmd_ready(a_rd_cmd_ready[IDX]), \
    .rd_addr(a_rd_addr[IDX]), \
    .rd_beats(a_rd_beats[IDX]), \
    .rd_valid(a_rd_valid[IDX]), \
    .rd_ready(a_rd_ready[IDX]), \
    .rd_data(a_rd_data[IDX]), \
    .rd_last(a_rd_last[IDX]), \
    .rd_error(a_rd_error[IDX]), \
    .rd_done_valid(a_rd_done_valid[IDX]), \
    .rd_done_ready(a_rd_done_ready[IDX]), \
    .rd_done_error(a_rd_done_error[IDX]), \
    .wr_cmd_valid(a_wr_cmd_valid[IDX]), \
    .wr_cmd_ready(a_wr_cmd_ready[IDX]), \
    .wr_addr(a_wr_addr[IDX]), \
    .wr_beats(a_wr_beats[IDX]), \
    .wr_valid(a_wr_valid[IDX]), \
    .wr_ready(a_wr_ready[IDX]), \
    .wr_data(a_wr_data[IDX]), \
    .wr_strb(a_wr_strb[IDX]), \
    .wr_last(a_wr_last[IDX]), \
    .wr_done_valid(a_wr_done_valid[IDX]), \
    .wr_done_ready(a_wr_done_ready[IDX]), \
    .wr_done_error(a_wr_done_error[IDX])

(* keep_hierarchy = "yes" *)
module sanm_native_engine #(parameter int VARIANT=0) (
    output logic [3:0] fault_phase,
    output logic [5:0] fault_actors,
    `include "engine_ports.svh"
);
    localparam int ACTORS = 7;
    localparam logic [ACTORS-1:0][6:0] READ_MASK =
        {7'b0000011,7'b0000000,7'b0000100,7'b1001000,7'b1010101,7'b1111111,7'b0000100};
    localparam logic [ACTORS-1:0][6:0] WRITE_MASK =
        {7'b0000001,7'b0001000,7'b0010000,7'b0100000,7'b1100000,7'b1111001,7'b0001000};
    logic [ACTORS-1:0][6:0] a_rd_cmd_valid;
    logic [ACTORS-1:0][6:0] a_rd_cmd_ready;
    logic [ACTORS-1:0][6:0] [31:0] a_rd_addr;
    logic [ACTORS-1:0][6:0] [15:0] a_rd_beats;
    logic [ACTORS-1:0][6:0] a_rd_valid;
    logic [ACTORS-1:0][6:0] a_rd_ready;
    logic [ACTORS-1:0][6:0] [127:0] a_rd_data;
    logic [ACTORS-1:0][6:0] a_rd_last;
    logic [ACTORS-1:0][6:0] a_rd_error;
    logic [ACTORS-1:0][6:0] a_rd_done_valid;
    logic [ACTORS-1:0][6:0] a_rd_done_ready;
    logic [ACTORS-1:0][6:0] a_rd_done_error;
    logic [ACTORS-1:0][6:0] a_wr_cmd_valid;
    logic [ACTORS-1:0][6:0] a_wr_cmd_ready;
    logic [ACTORS-1:0][1:0] a_wr_row_mode;
    for (genvar owner=0; owner<ACTORS; owner++) begin : row_modes
        if (owner!=1) assign a_wr_row_mode[owner] = 2'd0;
    end
    logic [ACTORS-1:0][6:0] [31:0] a_wr_addr;
    logic [ACTORS-1:0][6:0] [15:0] a_wr_beats;
    logic [ACTORS-1:0][6:0] a_wr_valid;
    logic [ACTORS-1:0][6:0] a_wr_ready;
    logic [ACTORS-1:0][6:0] [127:0] a_wr_data;
    logic [ACTORS-1:0][6:0] [15:0] a_wr_strb;
    logic [ACTORS-1:0][6:0] a_wr_last;
    logic [ACTORS-1:0][6:0] a_wr_done_valid;
    logic [ACTORS-1:0][6:0] a_wr_done_ready;
    logic [ACTORS-1:0][6:0] a_wr_done_error;
    logic [11:0][31:0] job;
    logic [9:0][31:0] scalars;
    logic [31:0] epoch;
    logic [3:0] phase;
    logic [5:0] cfg_valid, cfg_ready, done_valid, done_ready, done_error, actor_active;
    logic abort_bus, fabric_drained, clear_actors, busy;
    wire transfer_fault = (|(rd_valid & rd_error)) ||
                          (|(rd_done_valid & rd_done_error)) ||
                          (|(wr_done_valid & wr_done_error));
    wire actor_reset_n = rst_n && !clear_actors;
    wire job_start = start_valid && start_ready;
    logic [1:0] dense_stage;
    logic [31:0] weight_base, sum_base, bias_base, weight_scale;
    logic [7:0] weight_zero;
    logic [31:0] attention_projection, filtered, taps_base, norm_gamma, norm_beta, norm_eps;
    logic [31:0] dense_lo, dense_hi, norm_lo, norm_hi, dense_input_lo, dense_input_hi;
    logic [31:0] final_lo, final_hi, range_lo, range_hi;
    logic range_valid, range_ready, attention_ranges_ok, attention_error;
    logic [1:0] range_head;
    logic [31:0] dense_src, dense_dst;
    logic ticket_valid, ticket_ready, v_valid, v_ready;
    logic [31:0] ticket_epoch, ticket_absmax;
    logic [3:0] ticket_plane;
    logic [511:0] v_data;
    logic produce_ticket_valid, produce_ticket_ready, produce_v_valid, produce_v_ready;
    logic [31:0] produce_ticket_epoch, produce_ticket_absmax;
    logic [3:0] produce_ticket_plane;
    logic [511:0] produce_v_data;
    logic [3:0] actor_progress;
    logic matrix_issue;
    logic [8:0] matrix_used;
    logic filter_fp_valid, filter_fp_ready, filter_result_valid, filter_result_ready;
    logic [3:0] filter_fp_op;
    logic [31:0] filter_fp_a, filter_fp_b, filter_result;
    logic norm_fp_valid, norm_fp_ready, norm_result_valid, norm_result_ready, norm_fp_flush;
    logic [3:0] norm_fp_op;
    logic [31:0] norm_fp_a, norm_fp_b, norm_result;

    // CTC and metadata use the same scheduler bit in disjoint phases,
    // but distinct memory requesters. The ordinary layer schedule is intact.
    `include "ctc_shared_wires.svh"
    wire ctc_phase = phase == 4'd9;
    wire meta_ready, meta_done, meta_error, ctc_busy, ctc_done, ctc_failed;
    assign cfg_ready[0] = ctc_phase ? !ctc_busy : meta_ready;
    assign done_valid[0] = ctc_phase ? ctc_done : meta_done;
    assign done_error[0] = ctc_phase ? ctc_failed : meta_error;
    sanm_ctc_job ctc (
        .clk, .rst_n(actor_reset_n), .start(ctc_phase && cfg_valid[0] && !ctc_busy),
        .rows(job[9][7:0]), .classes(job[10][14:0]), .scale(job[3]),
        .activation_zero(job[4][7:0]), .weight_zero(job[4][15:8]),
        .activation_base(job[0]), .weight_base(job[2]), .result_base(job[1]),
        .busy(ctc_busy), .done_valid(ctc_done), .failed(ctc_failed),
        .done_ready(ctc_phase && done_ready[0]),
        `include "ctc_job_connections.svh"
        `SANM_ACTOR_MEMORY(6));

    assign fault_phase = phase;
    assign fault_actors = done_valid & done_ready & done_error;
    sanm_native_scheduler scheduler (.transfer_fault(transfer_fault && !ctc_phase), .*);
    sanm_native_addresses addresses (.*);
    sanm_native_fabric #(.ACTORS(ACTORS),.RD_ACCESS(READ_MASK),.WR_ACCESS(WRITE_MASK)) fabric
        (.abort(abort_bus), .drained(fabric_drained), .*);
    sanm_native_metadata metadata (.clk, .rst_n(actor_reset_n),
        .cfg_valid(cfg_valid[0] && !ctc_phase), .cfg_ready(meta_ready), .cfg_store(phase == 7),
        .param_base(job[4]), .workspace_base(job[5]), .final_min(final_lo), .final_max(final_hi),
        .scalars, .done_valid(meta_done), .done_ready(done_ready[0] && !ctc_phase),
        .done_error(meta_error), `SANM_ACTOR_MEMORY(0));
    sanm_native_ranges ranges(.clk,.rst_n(actor_reset_n),.job_start,.phase,
        .norm_done(done_valid[2] && done_ready[2]),.dense_done(done_valid[1] && done_ready[1]),
        .norm_lo,.norm_hi,.dense_lo,.dense_hi,.range_valid,.range_ready,.range_head,
        .range_lo,.range_hi,.attention_ranges_ok,.dense_input_lo,.dense_input_hi,.final_lo,.final_hi);

    // Phase-specific DDR aliases. Norm1 and norm2 share the accumulator plane
    // with QKV and FFN. Dense caches each short input before reusing the plane.
    always_comb begin
        case (dense_stage)
            1: begin dense_src=job[7]; dense_dst=attention_projection; end
            3: begin dense_src=job[8]; dense_dst=job[1]; end
            default: begin dense_src=job[8]; dense_dst=job[8]; end
        endcase
    end
    sanm_dense_actor #(.VARIANT(VARIANT)) dense (.clk, .rst_n(actor_reset_n),
        `include "ctc_dense_connections.svh"
        .cfg_valid(cfg_valid[1]), .cfg_ready(cfg_ready[1]), .cfg_stage(dense_stage),
        .cfg_epoch(epoch), .cfg_rows(job[9][7:0]), .cfg_valid_rows(job[10][7:0]),
        .cfg_input_width(job[11][9:0]), .cfg_src_base(dense_src), .cfg_dst_base(dense_dst),
        .cfg_weight_base(weight_base), .cfg_sum_base(sum_base), .cfg_bias_base(bias_base),
        .cfg_mask_base(job[5]), .cfg_payload_base(job[8]), .cfg_skip_base(job[7]),
        .cfg_weight_scale(weight_scale), .cfg_weight_zero(weight_zero),
        .cfg_range_lo(dense_input_lo), .cfg_range_hi(dense_input_hi),
        .ticket_valid(produce_ticket_valid),.ticket_ready(produce_ticket_ready),
        .ticket_epoch(produce_ticket_epoch),.ticket_plane(produce_ticket_plane),
        .ticket_absmax(produce_ticket_absmax),.v_valid(produce_v_valid),
        .v_ready(produce_v_ready),.v_data(produce_v_data),
        .done_valid(done_valid[1]),.done_ready(done_ready[1]),
        .done_error(done_error[1]),.done_lo(dense_lo),.done_hi(dense_hi),
        .progress(actor_progress[0]),.matrix_issue,.matrix_used,.wr_row_mode(a_wr_row_mode[1]),
        `SANM_ACTOR_MEMORY(1));
    sanm_native_fifo #(.WIDTH(68),.DEPTH(VARIANT==0 ? 4 : 12)) head_tickets (
        .clk,.rst_n(actor_reset_n),.s_valid(produce_ticket_valid),.s_ready(produce_ticket_ready),
        .s_data({produce_ticket_epoch,produce_ticket_plane,produce_ticket_absmax}),
        .m_valid(ticket_valid),.m_ready(ticket_ready),.m_data({ticket_epoch,ticket_plane,ticket_absmax}));
    sanm_native_fifo #(.WIDTH(512),.DEPTH(512),.STORAGE("block"),.HEAD_CREDIT(1)) projected_v (
        .clk,.rst_n(actor_reset_n),.s_valid(produce_v_valid),.s_ready(produce_v_ready),
        .s_data(produce_v_data),.m_valid(v_valid),.m_ready(v_ready),.m_data(v_data));
    sanm_norm_actor #(.EXTERNAL_FP(1)) norm (.clk,.rst_n(actor_reset_n),
        .cfg_valid(cfg_valid[2]),.cfg_ready(cfg_ready[2]),.cfg_second(phase == 4),
        .cfg_rows(job[9][7:0]),.cfg_input_width(job[11][9:0]),.cfg_eps(norm_eps),
        .cfg_gamma_base(norm_gamma),.cfg_beta_base(norm_beta),.cfg_input_base(job[0]),
        .cfg_proj_base(attention_projection),.cfg_filter_base(filtered),.cfg_skip_base(job[7]),
        .cfg_output_base(job[8]),.done_valid(done_valid[2]),.done_ready(done_ready[2]),
        .done_error(done_error[2]),.done_lo(norm_lo),.done_hi(norm_hi),
        .progress(actor_progress[1]),
        .fp_s_valid(norm_fp_valid),.fp_s_ready(norm_fp_ready),.fp_s_op(norm_fp_op),
        .fp_s_a(norm_fp_a),.fp_s_b(norm_fp_b),.fp_m_valid(norm_result_valid),
        .fp_m_ready(norm_result_ready),.fp_m_data(norm_result),.fp_flush(norm_fp_flush),`SANM_ACTOR_MEMORY(2));
    sanm_attention_actor #(.VARIANT(VARIANT)) attention (.clk,.rst_n(actor_reset_n),
        .cfg_valid(cfg_valid[3]),.cfg_ready(cfg_ready[3]),.cfg_epoch(epoch),
        .cfg_rows(job[9][7:0]),.cfg_valid_rows(job[10][7:0]),
        .cfg_qkv_base(job[8]),.cfg_context_base(job[7]),.cfg_workspace_base(job[5]),
        .ticket_valid,.ticket_ready,.ticket_epoch,.ticket_plane,.ticket_absmax,
        .range_valid,.range_ready,.range_head,.range_lo,.range_hi,
        .done_valid(done_valid[3]),.done_ready(done_ready[3]),.done_error(attention_error),
        .progress(actor_progress[2]),`SANM_ACTOR_MEMORY(3));
    assign done_error[3] = attention_error || !attention_ranges_ok;
    sanm_filter_actor #(.GUARD_STORAGE(VARIANT==2)) filter (.clk,.rst_n(actor_reset_n),
        .cfg_valid(cfg_valid[4]),.cfg_ready(cfg_ready[4]),.cfg_rows(job[9][7:0]),
        .cfg_valid_rows(job[10][7:0]),.cfg_taps_base(taps_base),.cfg_output_base(filtered),
        .v_valid,.v_ready,.v_data,.done_valid(done_valid[4]),.done_ready(done_ready[4]),
        .done_error(done_error[4]),.progress(actor_progress[3]),
        .fp_s_valid(filter_fp_valid),.fp_s_ready(filter_fp_ready),.fp_s_op(filter_fp_op),
        .fp_s_a(filter_fp_a),.fp_s_b(filter_fp_b),.fp_m_valid(filter_result_valid),
        .fp_m_ready(filter_result_ready),.fp_m_data(filter_result),`SANM_ACTOR_MEMORY(4));
    // Norm and filter have disjoint stage lifetimes. Address, operands and
    // output all follow the same registered stage, held through every reply.
    logic [3:0] previous_phase;
    logic shared_fp_ready, shared_result_valid;
    logic [31:0] shared_result;
    wire use_filter = phase == 2;
    wire use_norm = phase == 1 || phase == 4;
    always_ff @(posedge clk) previous_phase <= phase;
    wire math_reset_n = actor_reset_n && (phase == previous_phase) &&
                        (use_filter || (use_norm && !norm_fp_flush));
    assign filter_fp_ready = use_filter && shared_fp_ready;
    assign norm_fp_ready = use_norm && shared_fp_ready;
    assign filter_result_valid = use_filter && shared_result_valid;
    assign norm_result_valid = use_norm && shared_result_valid;
    assign filter_result = shared_result;
    assign norm_result = shared_result;
    vflow_retimed_fp_lane #(.OP_MASK(10'h05f)) norm_filter_math (.clk,.rst_n(math_reset_n),
        .s_valid(use_filter ? filter_fp_valid : use_norm && norm_fp_valid),
        .s_ready(shared_fp_ready),.s_op(use_filter ? filter_fp_op : norm_fp_op),
        .s_a(use_filter ? filter_fp_a : norm_fp_a),.s_b(use_filter ? filter_fp_b : norm_fp_b),
        .m_valid(shared_result_valid),.m_ready(use_filter ? filter_result_ready : use_norm && norm_result_ready),
        .m_data(shared_result));
    logic observed_rd_wait;
    sanm_native_read_wait read_wait(.clk,.rst_n(actor_reset_n),.job_start,
        .command_fire(rd_cmd_valid & rd_cmd_ready),.data_valid(rd_valid),.data_ready(rd_ready),
        .data_last(rd_last),.rejected(rd_done_valid & rd_done_ready & rd_done_error),
        .observed_rd_wait);
    sanm_native_metrics #(.VARIANT(VARIANT)) metrics (.clk,.rst_n(actor_reset_n),
        .job_start,.workspace_base(args[5]),.rows(args[9][7:0]),.valid_rows(args[10][7:0]),
        .input_width(args[11][9:0]),.phase,.actor_active(actor_active[4:1]),.actor_progress,
        .matrix_issue,.matrix_used,.observed_rd_fire(rd_valid & rd_ready),
        .observed_wr_fire(wr_valid & wr_ready),.observed_rd_stall(rd_valid & ~rd_ready),
        .observed_wr_stall(wr_valid & ~wr_ready),.observed_rd_wait,
        .observed_cmd_stall((|(rd_cmd_valid & ~rd_cmd_ready)) || (|(wr_cmd_valid & ~wr_cmd_ready))),
        .flush_valid(cfg_valid[5]),.flush_ready(cfg_ready[5]),.done_valid(done_valid[5]),
        .done_ready(done_ready[5]),.done_error(done_error[5]),`SANM_ACTOR_MEMORY(5));
endmodule
`undef SANM_ACTOR_MEMORY
