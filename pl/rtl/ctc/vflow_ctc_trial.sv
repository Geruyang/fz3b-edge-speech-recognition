`timescale 1ns/1ps
// Isolated CTC scheduler. Activation codes are resident before submit. Each
// aligned weight tile is two 4 KiB bursts, including padding in the last tile.
module vflow_ctc_trial (
    input logic clk, rst, submit,
    input logic [7:0] rows,
    input logic [14:0] classes,
    input logic stream_meta,
    output logic idle, failed, complete,
    output logic read_cmd,
    input logic read_ready,
    output logic [23:0] byte_offset,
    output logic [7:0] read_len_m1,
    input logic rd_valid, rd_last, rd_error,
    input logic [127:0] rd_data,
    output logic rd_ready,
    output logic tile_valid,
    input logic tile_ready, tile_done,
    output logic [10:0] tile_id,
    output logic [3:0] row_group,
    output logic [15:0] row_mask, col_mask,
    input logic weight_re,
    input logic [8:0] weight_addr,
    output logic [127:0] weight_data,
    output logic [1023:0] active_metadata,
    // Ordered, finite FP32 restored scores. The upstream restores the
    // original cast, multiply and bias in that order, masking padding.
    input logic score_valid,
    input logic [7:0] score_row,
    input logic [14:0] score_col,
    input logic [31:0] score_bits,
    input logic scores_drained,
    output logic winner_valid,
    input logic winner_ready,
    output logic [7:0] winner_row,
    output logic [14:0] winner_id,
    input logic physical_mode,
    output logic arvalid,
    input logic arready,
    output logic [31:0] araddr,
    output logic [7:0] arlen,
    input logic rvalid,
    output logic rready,
    input logic [127:0] rdata,
    input logic rlast,
    input logic [1:0] rresp,
    output logic logical_accepted
);
    typedef enum logic [2:0] {Idle, Run, FlushScores, Winners, Fault} state_t;
    state_t state;
    logic [7:0] nrows;
    logic [14:0] nclasses;
    logic [10:0] tile_count, fetch_id;
    logic fetching, owns_matrix, use_meta;
    logic [1:0] read_part;
    logic [7:0] word_count;
    logic [1:0] full;
    (* ram_style="block" *) logic [127:0] weights[0:1023];
    logic [127:0] metadata[0:15];
    for(genvar word_index=0;word_index<8;word_index++) begin : metadata_words
        assign active_metadata[128*word_index+:128]=metadata[{tile_id[0],3'(word_index)}];
    end
    logic [31:0] best_value[0:191];
    logic [14:0] best_id[0:191];
    logic [10:0] score_tile;
    logic [7:0] next_row;
    logic [3:0] next_lane;
    logic all_scores;
    logic [31:0] value_order;
    // ±0 compare equal. Class order is increasing for each row.
    assign value_order = score_bits[30:0] == 0 ? 32'h80000000 :
                         score_bits[31] ? ~score_bits : score_bits ^ 32'h80000000;
    assign idle = state==Idle;
    assign failed = state==Fault;
    assign read_cmd = state==Run && fetch_id<tile_count && !full[fetch_id[0]] && !fetching;
    assign rd_ready = state==Run && fetching;
    assign byte_offset = read_part==2 ? {tile_count,13'b0}+{6'b0,fetch_id,7'b0} :
                                       {fetch_id,read_part[0],12'b0};
    assign read_len_m1 = read_part==2 ? 8'd7 : 8'd255;
    assign tile_valid = state==Run && full[tile_id[0]] && !owns_matrix;
    assign winner_valid = state==Winners;
    assign winner_id = best_id[winner_row];
    for (genvar i=0;i<16;i++) begin : tails
        assign row_mask[i] = ({1'b0,row_group,4'b0}+9'(i)) < {1'b0,nrows};
        assign col_mask[i] = ({1'b0,tile_id,4'b0}+16'(i)) < {1'b0,nclasses};
    end
    logic port_cmd_ready, port_valid, port_last, port_error, done_valid, done_error;
    logic [127:0] port_data,last_data;
    logic pending_last;
    wire accept_port = rd_ready && !pending_last;
    wire accept_done = !pending_last || rd_ready;
    sanm_native_axi_port #(.READ_ONLY(1'b1)) transport(
        .clk,.rst_n(!rst),.rd_cmd_valid(physical_mode && read_cmd),.rd_cmd_ready(port_cmd_ready),
        .rd_addr({8'b0,byte_offset}),.rd_beats({8'b0,read_len_m1}+16'd1),
        .rd_valid(port_valid),.rd_ready(accept_port),.rd_data(port_data),.rd_last(port_last),.rd_error(port_error),
        .rd_done_valid(done_valid),.rd_done_ready(accept_done),.rd_done_error(done_error),
        .arvalid,.arready,.araddr,.arlen,.rvalid,.rready,.rdata,.rlast,.rresp,
        .wr_cmd_valid(1'b0),.wr_cmd_ready(),.wr_addr('0),.wr_beats('0),.wr_valid(1'b0),.wr_ready(),
        .wr_data('0),.wr_strb('0),.wr_last(1'b0),.wr_done_valid(),.wr_done_ready(1'b1),.wr_done_error(),
        .awvalid(),.awready(1'b0),.awaddr(),.awlen(),.wvalid(),.wready(1'b0),.wdata(),.wstrb(),.wlast(),.bvalid(1'b0),.bready(),.bresp('0));
    always_ff @(posedge clk) begin
        if(rst) pending_last<=0;
        else begin
            if(port_valid && port_last && accept_port && !port_error) begin
                pending_last<=1; last_data<=port_data;
            end
            if(done_valid && accept_done) pending_last<=0;
        end
    end
    wire chosen_ready = physical_mode ? port_cmd_ready : read_ready;
    assign logical_accepted = read_cmd && chosen_ready;
    wire chosen_valid = physical_mode ? ((port_valid && (!port_last || port_error)) ||
                                          (done_valid && (pending_last || done_error))) : rd_valid;
    wire chosen_last = physical_mode ? (pending_last && done_valid) : rd_last;
    wire chosen_error = physical_mode ? ((port_valid && port_error) || (done_valid && done_error)) : rd_error;
    wire [127:0] chosen_data = physical_mode ? (chosen_last ? last_data : port_data) : rd_data;
    wire accepted_read = chosen_valid && rd_ready;
    wire bad_read = accepted_read && (chosen_error || chosen_last != (word_count==read_len_m1));
    wire take_score = score_valid && (state==Run || state==FlushScores);
    wire bad_score = take_score && (all_scores || score_row!=next_row ||
                      score_col!={score_tile,next_lane} || score_bits[30:23]==8'hff);
    always_ff @(posedge clk) begin
        if (weight_re) weight_data <= weights[{tile_id[0],weight_addr}];
        if (accepted_read && !bad_read) begin
            if(read_part==2) metadata[{fetch_id[0],word_count[2:0]}] <= chosen_data;
            else weights[{fetch_id[0],read_part[0],word_count}] <= chosen_data;
        end
        if (!rst && take_score && !bad_score) begin
            if (score_col==0 || value_order > best_value[score_row]) begin
                best_value[score_row] <= value_order;
                best_id[score_row] <= score_col;
            end
        end
    end
    always_ff @(posedge clk) begin
        complete <= 0;
        if (rst) begin state<=Idle; fetching<=0; full<=0; owns_matrix<=0; end
        else if (bad_score) state<=Fault;
        else begin
          if (take_score) begin
              if(next_lane==15 || score_col==nclasses-1'b1) begin
                  next_lane<=0;
                  if(next_row==nrows-1'b1) begin
                      next_row<=0; score_tile<=score_tile+1'b1;
                      if(score_col==nclasses-1'b1) all_scores<=1;
                  end else next_row<=next_row+1'b1;
              end else next_lane<=next_lane+1'b1;
          end
          case (state)
          Idle: if(submit) begin
              if(rows==0 || rows>192 || classes==0 || classes>25055) state<=Fault;
              else begin
                  state<=Run; nrows<=rows; nclasses<=classes;
                  tile_count<=11'(({1'b0,classes}+16'd15)>>4);
                  fetch_id<=0; read_part<=0; use_meta<=stream_meta; word_count<=0;
                  tile_id<=0; row_group<=0; winner_row<=0;
                  score_tile<=0; next_row<=0; next_lane<=0; all_scores<=0;
              end
          end
          Run: if (bad_read) state<=Fault;
          else begin
              if(read_cmd && chosen_ready) fetching<=1;
              if(accepted_read) begin
                  word_count<=word_count+1'b1;
                  if(chosen_last) begin
                      fetching<=0; word_count<=0;
                      if(read_part==(use_meta ? 2'd2 : 2'd1)) begin
                          full[fetch_id[0]]<=1; fetch_id<=fetch_id+1'b1; read_part<=0;
                      end else read_part<=read_part+1'b1;
                  end
              end
              if(tile_valid && tile_ready) owns_matrix<=1;
              if(owns_matrix && tile_done) begin
                  owns_matrix<=0;
                  if(({1'b0,row_group,4'b0}+9'd16)>={1'b0,nrows}) begin
                      full[tile_id[0]]<=0; row_group<=0; tile_id<=tile_id+1'b1;
                      if(tile_id+1'b1==tile_count) state<=FlushScores;
                  end else row_group<=row_group+1'b1;
              end
          end
          FlushScores: if(scores_drained) state<=all_scores ? Winners : Fault;
          Winners: if(winner_ready) begin
              if(winner_row==nrows-1'b1) begin complete<=1; state<=Idle; end
              else winner_row<=winner_row+1'b1;
          end
          Fault: state<=Fault;
          default: state<=Fault;
          endcase
        end
    end
endmodule
