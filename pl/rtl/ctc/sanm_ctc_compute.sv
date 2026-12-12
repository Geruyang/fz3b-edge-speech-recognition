// The scheduler still validates the scalar stream and transaction length. The
// optional redundant winner checker is for differential simulation, not release.
module sanm_ctc_compute #(parameter bit CHECK_DUPLICATE_WINNER = 1'b0) (
    input logic clk, rst, submit,
    input logic [7:0] rows,
    input logic [14:0] classes,
    input logic [7:0] activation_zero, weight_zero,
    input logic [31:0] scale,
    output logic failed, complete,
    output logic  ctc_flush,
    output logic  ctc_s_valid,
    input logic  ctc_s_ready,
    output logic [431:0] ctc_dots,
    output logic [511:0] ctc_correction,
    output logic [511:0] ctc_bias,
    output logic [18:0] ctc_row_sum,
    output logic [7:0] ctc_weight_zero,
    output logic [31:0] ctc_product_scale,
    output logic [1:0] ctc_s_tag,
    input logic  ctc_m_valid,
    output logic  ctc_m_ready,
    input logic [511:0] ctc_m_data,
    input logic [1:0] ctc_m_tag,
    output logic read_cmd,
    input logic read_ready,
    output logic [23:0] byte_offset,
    output logic [7:0] read_len_m1,
    input logic rd_valid, rd_last, rd_error,
    input logic [127:0] rd_data,
    output logic rd_ready, tile_valid,
    input logic tile_ready,
    output logic [10:0] tile_id,
    output logic [3:0] row_group,
    output logic [15:0] row_mask, col_mask,
    input logic weight_re,
    input logic [8:0] weight_addr,
    output logic [127:0] weight_data,
    input logic phase_valid, phase_last,
    output logic phase_ready,
    input logic [7:0] phase_row,
    input logic [3:0] phase_mask,
    input logic [3:0][18:0] phase_sums,
    input logic [3:0][15:0][26:0] phase_dots,
    output logic winner_valid,
    input logic winner_ready,
    output logic [7:0] winner_row,
    output logic [14:0] winner_class,
    output logic [31:0] winner_bits,
    output logic audit_valid,
    output logic [7:0] audit_row,
    output logic [14:0] audit_class,
    output logic [31:0] audit_bits,
    output logic [2:0] occupancy
);
    logic [1023:0] metadata;
    logic scheduler_fault, retire_fault, await_commit, monitor_valid, monitor_ready;
    logic [7:0] monitor_row;
    logic [14:0] monitor_class;
    logic scheduler_done, result_pending;
    logic raw_valid, raw_ready;
    wire phase_push = phase_valid && phase_ready;
    // A single empty completion phase at a row tail needs no FIFO entry.
    logic waiting_for_rows, release_tile;
    wire final_group = ({1'b0,row_group,4'b0} + 9'd16) >= {1'b0,rows};
    wire tile_done = release_tile || (phase_push && phase_last && !final_group);
    vflow_ctc_trial scheduler (
        .clk,.rst,.submit,.rows,.classes,.stream_meta(1'b1),.physical_mode(1'b0),
        .idle(),.failed(scheduler_fault),.complete(scheduler_done),.read_cmd,.read_ready,.byte_offset,.read_len_m1,
        .rd_valid,.rd_last,.rd_error,.rd_data,.rd_ready,.tile_valid,.tile_ready,.tile_done,
        .tile_id,.row_group,.row_mask,.col_mask,.weight_re,.weight_addr,.weight_data,.active_metadata(metadata),
        .arvalid(),.arready(1'b0),.araddr(),.arlen(),.rvalid(1'b0),.rready(),.rdata('0),.rlast(1'b0),.rresp('0),.logical_accepted(),
        .score_valid(audit_valid),.score_row(audit_row),.score_col(audit_class),.score_bits(audit_bits),
        .scores_drained(await_commit),.winner_valid(monitor_valid),.winner_ready(monitor_ready),
        .winner_row(monitor_row),.winner_id(monitor_class)
    );
    // One column per cycle. Carry the column index with its data and suppress
    // admission until the final corrected word commits to the selected class tile.
    logic [3:0] meta_col;
    logic reading_meta;
    logic [2:0] meta_valid;
    logic [3:0] index_read, index_delta, index_product;
    logic [31:0] column_sum_q, delta_q, product_q;
    logic [15:0][31:0] corr;
    wire processing_meta = reading_meta || (|meta_valid);
    always_ff @(posedge clk) begin
        if (rst) begin
            reading_meta <= 0;
            meta_valid <= '0;
        end else begin
            meta_valid <= {meta_valid[1:0],reading_meta};
            if (tile_valid && tile_ready && row_group == 0) begin
                reading_meta <= 1;
                meta_col <= 0;
            end
            if (reading_meta) begin
                column_sum_q <= metadata[512+32*meta_col+:32];
                index_read <= meta_col;
                meta_col <= meta_col + 1'b1;
                if (meta_col == 15) reading_meta <= 0;
            end
            if (meta_valid[0]) begin
                delta_q <= 32'(weight_zero)*32'd512 - column_sum_q;
                index_delta <= index_read;
            end
            if (meta_valid[1]) begin
                product_q <= activation_zero * delta_q;
                index_product <= index_delta;
            end
            if (meta_valid[2]) corr[index_product] <= product_q;
        end
    end
    // The DSP result remains valid until phase_ready. Capture up to four rows
    // from that phase on consecutive edges using one synchronous BRAM port.
    logic [1:0] row_lane;
    logic [4:0] write_ptr, fetch_ptr, retire_ptr;
    wire [4:0] queued_rows = write_ptr - retire_ptr;
    wire have_space = write_ptr != (retire_ptr ^ 5'h10);
    wire last_lane = row_lane == 2'd3 || !phase_mask[row_lane + 2'd1];
    wire save_row = !rst && !processing_meta && phase_valid && (|phase_mask) && have_space;
    wire fetch_row = !rst && (fetch_ptr != write_ptr) && (!raw_valid || raw_ready);
    wire consume_row = raw_valid && raw_ready;
    assign phase_ready = !rst && !processing_meta && ((phase_mask == 0) || (have_space && last_lane));
    assign occupancy = queued_rows[4:2] + 3'(|queued_rows[1:0]);

    typedef struct packed {
        logic [7:0] row;
        logic [16:0] sum;
        logic [15:0][24:0] dots;
    } compact_row_t;
    // Use a flat packed word so Vivado recognizes one simple dual-port RAM.
    localparam integer ROW_WIDTH = $bits(compact_row_t);
    (* ram_style = "block" *) logic [ROW_WIDTH-1:0] row_buffer[0:15];
    logic [ROW_WIDTH-1:0] output_word;
    compact_row_t input_row, output_row;
    wire [ROW_WIDTH-1:0] input_word = input_row;
    assign output_row = output_word;
    wire [15:0][26:0] output_dots;
    assign input_row.row = {phase_row[7:2],row_lane};
    assign input_row.sum = phase_sums[row_lane][16:0];
    for (genvar c=0; c<16; c++) begin : g_dot_width
        // K=512 unsigned bytes: the maximum dot is 33,292,800 and sum is 130,560.
        assign input_row.dots[c] = phase_dots[row_lane][c][24:0];
        assign output_dots[c] = {2'b0,output_row.dots[c]};
    end
    always_ff @(posedge clk) begin
        if (save_row) row_buffer[write_ptr[3:0]] <= input_word;
        if (fetch_row) output_word <= row_buffer[fetch_ptr[3:0]];
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            write_ptr <= 0; fetch_ptr <= 0; retire_ptr <= 0;
            row_lane <= 0; raw_valid <= 0; waiting_for_rows <= 0;
        end else begin
            if (save_row) begin
                write_ptr <= write_ptr + 1'b1;
                row_lane <= last_lane ? 2'd0 : row_lane + 1'b1;
            end
            if (fetch_row) fetch_ptr <= fetch_ptr + 1'b1;
            if (consume_row) retire_ptr <= retire_ptr + 1'b1;
            if (!raw_valid || raw_ready) raw_valid <= fetch_row;
            if (phase_push && phase_last && final_group) waiting_for_rows <= 1;
            if (release_tile) waiting_for_rows <= 0;
        end
    end
    // A group change within this vocabulary tile preserves bias/correction.
    // Keep the final group's ownership until restore has captured every row.
    // Parallel weight DMA may continue to populate the other tile bank.
    assign release_tile = waiting_for_rows && (write_ptr == fetch_ptr) && (!raw_valid || raw_ready);

    ctc_retire_test_top_restore_client restore_greedy (
        .ctc_flush,.ctc_s_valid,.ctc_s_ready,.ctc_dots,.ctc_correction,.ctc_bias,.ctc_row_sum,.ctc_weight_zero,.ctc_product_scale,.ctc_s_tag,.ctc_m_valid,.ctc_m_ready,.ctc_m_data,.ctc_m_tag,
        .clk,.rst,.abort_job(scheduler_fault),.submit,.rows,.classes,.commit(await_commit),
        .raw_valid,.raw_ready,.raw_row(output_row.row),.raw_tile(tile_id),
        .dots(output_dots),.correction(corr),.bias(metadata[511:0]),
        .row_sum({2'b0,output_row.sum}),.weight_zero,.scale,.idle(),.fault(retire_fault),.commit_ready(await_commit),
        .winner_valid(result_pending),.winner_ready(winner_ready && monitor_valid),.winner_row,.winner_class,.winner_bits,
        .score_valid(),.score_ready(),.scores(),.score_row(),.score_tile(),
        .audit_valid,.audit_row,.audit_class,.audit_bits
    );
    assign winner_valid = result_pending && monitor_valid;
    assign monitor_ready = result_pending && winner_ready;
    assign failed = scheduler_fault || retire_fault ||
                    (CHECK_DUPLICATE_WINNER && winner_valid &&
                     (winner_row!=monitor_row || winner_class!=monitor_class));
    assign complete = scheduler_done;
endmodule
