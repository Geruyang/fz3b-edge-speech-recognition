// Full 512-channel job. Parameters use 32-bit beats; output uses four 128-bit
// beats per tile per row. Data and write completions are separate handshakes.
module sanm_filter_actor #(
    parameter int unsigned MACS=11,
    parameter bit GUARD_STORAGE=0
) (
    input logic clk,rst_n,
    input logic cfg_valid, output logic cfg_ready,
    input logic [7:0] cfg_rows,cfg_valid_rows,
    input logic [31:0] cfg_taps_base,cfg_output_base,
    input logic v_valid, output logic v_ready, input logic [511:0] v_data,
    output logic done_valid,input logic done_ready,output logic done_error,output logic progress,
    output logic fp_s_valid,input logic fp_s_ready,output logic [3:0] fp_s_op,
    output logic [31:0] fp_s_a,fp_s_b,input logic fp_m_valid,
    output logic fp_m_ready,input logic [31:0] fp_m_data,
    `include "actor_mem_ports.svh"
);
    typedef enum logic [1:0] {IDLE,RUN,REPORT,FAULT} job_state_t;
    typedef enum logic [1:0] {CONFIGURE,READ_COMMAND,READ_DATA,READ_IDLE} reader_state_t;
    typedef enum logic [2:0] {GATHER,WRITE_COMMAND,FETCH,WRITE_DATA,WRITE_RECEIPT,WAIT_FINAL_READ} writer_state_t;
    job_state_t job;
    reader_state_t reader;
    writer_state_t writer;
    logic [7:0] rows,valid_rows,weight_count,emit_row;
    logic [5:0] input_tile,output_tile;
    logic [1:0] emit_group;
    logic [31:0] tap_cursor,output_base;
    logic tile_cfg_ready,tile_v_ready,tile_w_ready,tile_valid,tile_done,tile_error;
    logic [7:0] tile_row;
    logic [8:0] tile_col;
    logic [31:0] tile_data;
    wire transfer_in=job==RUN && reader==READ_DATA;
    wire transfer_out=job==RUN && writer==GATHER;
    wire rd_fault=transfer_in && ((rd_valid[2] && rd_ready[2] && (rd_error[2] || rd_last[2]!=(weight_count==175))) ||
                  (rd_done_valid[2] && (rd_done_error[2] || weight_count!=176)));
    wire write_outstanding=writer==FETCH || writer==WRITE_DATA || writer==WRITE_RECEIPT;
    wire wr_fault=job==RUN && write_outstanding && wr_done_valid[4] &&
                  (wr_done_error[4] || writer!=WRITE_RECEIPT);
    assign cfg_ready=job==IDLE;
    assign done_valid=job==REPORT || job==FAULT;
    assign done_error=job==FAULT;
    assign v_ready=job==RUN && tile_v_ready;
    sanm_filter_tile #(.MACS(MACS),.GUARD_STORAGE(GUARD_STORAGE)) kernel(
        .clk,.rst_n,.cfg_valid(job==RUN && reader==CONFIGURE),.cfg_ready(tile_cfg_ready),
        .cfg_rows(rows),.cfg_valid_rows(valid_rows),.cfg_first_col({input_tile[4:0],4'b0}),
        .v_valid(v_valid && job==RUN),.v_ready(tile_v_ready),.v_data,
        .w_valid(rd_valid[2] && transfer_in),.w_ready(tile_w_ready),.w_data(rd_data[2][31:0]),
        .out_valid(tile_valid),.out_ready(transfer_out),.out_col(tile_col),.out_row(tile_row),.out_data(tile_data),
        .done_valid(tile_done),.done_ready(transfer_out),.done_error(tile_error),.progress,
        .fp_s_valid,.fp_s_ready,.fp_s_op,.fp_s_a,.fp_s_b,.fp_m_valid,.fp_m_ready,.fp_m_data);

    // Convert the compute order into a contiguous 64-byte slice per output row.
    logic [127:0] output_word;
    logic line_ready,result_valid;
    if (GUARD_STORAGE) begin : physical_result
        sanm_filter_guard_result storage (.clk,.rst_n,.wr_en(transfer_out && tile_valid),
            .wr_row(tile_row),.wr_lane(tile_col[3:0]),.wr_data(tile_data),
            .line_valid(job==RUN && writer==FETCH),.line_ready,.line_row(emit_row),.line_group(emit_group),
            .word_valid(result_valid),.word_ready(job==RUN && writer==WRITE_DATA && wr_ready[4]),.word_data(output_word));
    end else begin : wide_result
        assign line_ready=1;
        assign result_valid=1;
        for (genvar i=0;i<4;++i) begin : result_banks
            (* ram_style="block" *) logic [31:0] mem[1024];
            always_ff @(posedge clk) begin
                if (transfer_out && tile_valid && tile_col[1:0]==2'(i))
                    mem[{tile_row,tile_col[3:2]}] <= tile_data;
                if (writer==FETCH) output_word[i*32+:32] <= mem[{emit_row,emit_group}];
            end
        end
    end
    always_comb begin
        rd_cmd_valid='0; rd_addr='0; rd_beats='0; rd_ready='0; rd_done_ready='0;
        wr_cmd_valid='0; wr_addr='0; wr_beats='0; wr_valid='0; wr_data='0; wr_strb='0; wr_last='0; wr_done_ready='0;
        rd_cmd_valid[2]=job==RUN && reader==READ_COMMAND;
        rd_addr[2]=tap_cursor; rd_beats[2]=176;
        rd_ready[2]=transfer_in && tile_w_ready; rd_done_ready[2]=transfer_in;
        wr_cmd_valid[4]=job==RUN && writer==WRITE_COMMAND;
        wr_addr[4]=output_base+{13'b0,emit_row,11'b0}+{21'b0,output_tile[4:0],6'b0}; wr_beats[4]=4;
        wr_data[4]=output_word; wr_strb[4]=16'hffff; wr_last[4]=emit_group==3;
        wr_valid[4]=job==RUN && writer==WRITE_DATA && result_valid;
        wr_done_ready[4]=job==RUN && write_outstanding;
    end
    always_ff @(posedge clk) begin
        if (!rst_n) begin job<=IDLE; reader<=READ_IDLE; writer<=GATHER; end
        else case (job)
            IDLE: if (cfg_valid) begin
                rows<=cfg_rows; valid_rows<=cfg_valid_rows; tap_cursor<=cfg_taps_base; output_base<=cfg_output_base;
                input_tile<=0; output_tile<=0; reader<=CONFIGURE; writer<=GATHER;
                if (cfg_rows==0 || cfg_rows>192 || cfg_valid_rows==0 || cfg_valid_rows>cfg_rows ||
                    cfg_taps_base[1:0]!=0 || cfg_output_base[3:0]!=0 ||
                    cfg_taps_base>32'h3fffa800 || ({1'b0,cfg_output_base}+{14'b0,cfg_rows,11'b0})>33'h040000000)
                    job<=FAULT;
                else job<=RUN;
            end
            RUN: begin
                case (reader)
                    CONFIGURE: if (tile_cfg_ready) reader<=READ_COMMAND;
                    READ_COMMAND: if (rd_cmd_ready[2]) begin reader<=READ_DATA; weight_count<=0; end
                    READ_DATA: begin
                        if (rd_valid[2] && rd_ready[2]) weight_count<=weight_count+1'b1;
                        if (rd_done_valid[2]) begin
                            if (input_tile==31) reader<=READ_IDLE;
                            else begin input_tile<=input_tile+1'b1; tap_cursor<=tap_cursor+32'd704; reader<=CONFIGURE; end
                        end
                    end
                    default: reader<=READ_IDLE;
                endcase
                case (writer)
                    GATHER: if (tile_done) begin emit_group<=0; emit_row<=0; writer<=WRITE_COMMAND; end
                    WRITE_COMMAND: if (wr_cmd_ready[4]) writer<=FETCH;
                    FETCH: if (line_ready) writer<=WRITE_DATA;
                    WRITE_DATA: if (result_valid && wr_ready[4]) begin
                        if (emit_group==3) writer<=WRITE_RECEIPT;
                        else begin emit_group<=emit_group+1'b1; writer<=FETCH; end
                    end
                    WRITE_RECEIPT: if (wr_done_valid[4]) begin
                        emit_group<=0;
                        if (emit_row+1'b1!=rows) begin emit_row<=emit_row+1'b1; writer<=WRITE_COMMAND; end
                        else if (output_tile==31) begin
                            // A read-data channel may return its receipt after its last data beat.
                            if (reader==READ_IDLE || (reader==READ_DATA && rd_done_valid[2])) job<=REPORT;
                            else writer<=WAIT_FINAL_READ;
                        end else begin output_tile<=output_tile+1'b1; writer<=GATHER; end
                    end
                    WAIT_FINAL_READ: if (reader==READ_IDLE) job<=REPORT;
                    default: writer<=GATHER;
                endcase
                if (rd_fault || wr_fault || (transfer_out && tile_done && tile_error)) job<=FAULT;
            end
            REPORT: if (done_ready) job<=IDLE;
            // Fabric drains in-flight traffic; the scheduler clears all actors after a fault.
            FAULT: if (done_ready) job<=FAULT;
            default: job<=FAULT;
        endcase
    end
endmodule
