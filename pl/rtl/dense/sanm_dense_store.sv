// Retire one physical row of sixteen columns. All requests are byte-addressed.
module sanm_dense_store #(parameter int VARIANT=0) (
  input logic cached,cached_bad, input logic [511:0] cached_data, output logic take_cached,
  input logic clk,rst_n, start, input logic [1:0] stage,
  input logic [7:0] row, tile, rows, input logic [11:0] outputs,
  input logic [31:0] dst_base,mask_base,payload_base,skip_base,
  input logic first_output,last_output, input logic [511:0] packet,
  output logic cmd_valid,cmd_write, input logic cmd_ready,
  output logic [2:0] cmd_port, output logic [31:0] cmd_addr, output logic [15:0] cmd_beats,
  output logic put_valid, input logic put_ready, output logic [127:0] put_data,
  input logic read_valid, output logic read_ready, input logic [127:0] read_data,
  input logic end_valid, output logic end_ready, input logic end_error,
  output logic final_range_valid, input logic final_range_ready, output logic [31:0] final_lo,final_hi,
  output logic finished,failed,progress
);
  typedef enum logic [4:0] {Idle, Prepare, RawCmd, RawWords, RawDone,
    LiteralCmd, LiteralWords, LiteralDone, SaveMask, MaskCmd, MaskRead, MaskWord, MaskDone,
    CountWord, SkipCmd, SkipWords, SkipDone, FinalWords, End, WaitCached} state_t;
  state_t state;
  logic [511:0] word, residual, merged;
  logic [2:0] beat,n_literal;
  logic [9:0] next_cursor, base_cursor;
  logic [31:0] mask_word,mask_q;
  logic [7:0] drain_row;
  logic [3:0] drain_index;
  logic [11:0] mask_addr;
  assign mask_addr=state==SaveMask ? {row,tile[6:3]} : {drain_row,drain_index};
  if (VARIANT==2) begin : guarded_masks
    sanm_guard_scratch #(.WIDTH(32)) mask_memory(.clk,.ce(state inside {SaveMask,MaskRead}),
      .we(state==SaveMask),.address(mask_addr),.data(mask_word),.result(mask_q));
  end else if (VARIANT==1) begin : group_masks
    (* ram_style="block" *) logic [31:0] masks[0:3071];
    always_ff @(posedge clk) begin
      if (state==SaveMask) masks[mask_addr]<=mask_word;
      if (state==MaskRead) mask_q<=masks[mask_addr];
    end
  end else assign mask_q=32'b0;
  (* ram_style="distributed" *) logic [9:0] cursors[0:191];
  (* ram_style="distributed" *) logic [31:0] partial_masks[0:191];
  logic [3:0] quartet_mask;
  logic [2:0] count_now;
  logic [127:0] packed_beat;
  if (VARIANT!=0) begin : sparse_output
    sanm_quartet_order order_table(.clk,
      .capture(state==Idle && start && stage==2), .prepare(state==Prepare && stage==2),
      .packet,.held_word(word),.beat(beat[1:0]),.mask(quartet_mask),.count(count_now),.literal(packed_beat));
  end else begin
    assign quartet_mask=0;
    assign count_now=0;
    assign packed_beat=0;
  end
  logic [31:0] row_offset,metadata_offset;
  assign row_offset=(((32'(row)*32'(outputs))<<2)+(32'(tile)<<6));
  assign metadata_offset=(32'(row)<<13);
  assign base_cursor=tile==0 ? 10'd0 : cursors[row];
  logic [4:0] final_in,final_out;
  logic f_in_ready,f_out_valid,f_out_first,f_out_last;
  logic [31:0] f_data;
  sanm_final_residual_stream final_sum (
    .clk,.rst_n,.s_valid(state==FinalWords && final_in<16),.s_ready(f_in_ready),
    .s_residual(residual[32*final_in[3:0]+:32]),.s_projection(word[32*final_in[3:0]+:32]),
    .s_index({row,tile[4:0],final_in[3:0]}),.s_first(first_output && final_in==0),.s_last(last_output && final_in==15),
    .m_valid(f_out_valid),.m_ready(state==FinalWords),.m_data(f_data),.m_first(f_out_first),.m_last(f_out_last),
    .range_valid(final_range_valid),.range_ready(final_range_ready),.range_lo(final_lo),.range_hi(final_hi));
  // Issue once, after validating the whole residual and observing the first sum.
  // The transfer engine latches the command before collecting any W beats.
  logic final_cmd_sent;
  assign cmd_valid=(state inside {RawCmd,LiteralCmd,MaskCmd,SkipCmd}) ||
                   (state==FinalWords && !final_cmd_sent && final_out!=0);
  assign cmd_write=state!=SkipCmd;
  always_comb begin
    cmd_port=stage==3 ? 3'd0 : 3'd6; cmd_addr=dst_base+row_offset; cmd_beats=16'd4;
    case (state)
      RawCmd: if (stage==2) cmd_addr=payload_base+row_offset;
      LiteralCmd: begin cmd_addr=payload_base+metadata_offset+(32'(next_cursor-n_literal)<<4); cmd_beats=16'(n_literal); end
      MaskCmd: begin cmd_port=3; cmd_addr=mask_base+(32'(drain_row)<<13); cmd_beats=17; end

      SkipCmd: begin cmd_port=5; cmd_addr=skip_base+row_offset; end
      default: ;
    endcase
    put_valid=state inside {RawWords,LiteralWords,MaskWord,CountWord};
    put_data=word[128*beat[1:0]+:128];
    if (state==FinalWords) begin
      // A completed quartet stays untouched until its W handshake. Later
      // sums fill disjoint slices of merged, even during long write stalls.
      put_valid=final_cmd_sent && final_out[4:2]>beat;
      put_data=merged[128*beat[1:0]+:128];
    end
    if (state==LiteralWords) put_data=packed_beat;
    if (state==MaskWord) put_data={96'b0,mask_q};
    if (state==CountWord) put_data={118'b0,cursors[drain_row]};
  end
  assign read_ready=state==SkipWords;
  assign end_ready=state inside {RawDone,LiteralDone,MaskDone,SkipDone};
  assign take_cached=state==WaitCached && cached;
  assign finished=state==End;
  assign progress=(put_valid && put_ready) || (read_valid && read_ready) ||
                  (state==FinalWords && ((final_in<16 && f_in_ready) || f_out_valid));
  always_ff @(posedge clk) begin
    if (!rst_n) begin state<=Idle; failed<=0; end
    else case (state)
      Idle: if (start) begin word<=packet; failed<=0; beat<=0; state<=stage==3 ? WaitCached : Prepare; end
      Prepare: begin
        if (stage!=2 || VARIANT==0) state<=RawCmd;
        else begin
          n_literal<=count_now;
          next_cursor<=base_cursor+10'(count_now);
          cursors[row]<=base_cursor+10'(count_now);
          mask_word<=(tile[2:0]==0 ? 32'd0 : partial_masks[row]) |
                     (32'(quartet_mask)<<(4*tile[2:0]));
          partial_masks[row]<=(tile[2:0]==0 ? 32'd0 : partial_masks[row]) |
                     (32'(quartet_mask)<<(4*tile[2:0]));
          if (count_now!=0) state<=LiteralCmd;
          else state<=tile[2:0]==7 ? SaveMask : End;
        end
      end
      RawCmd: if (cmd_ready) begin beat<=0; state<=RawWords; end
      RawWords: if (put_ready) begin beat<=beat+1'b1; if (beat==3) state<=RawDone; end
      RawDone: if (end_valid) begin
        failed<=end_error; state<=End;
      end
      LiteralCmd: if (cmd_ready) begin beat<=0; state<=LiteralWords; end
      LiteralWords: if (put_ready) begin beat<=beat+1'b1; if (beat+1'b1==n_literal) state<=LiteralDone; end
      LiteralDone: if (end_valid) begin failed<=end_error; state<=!end_error && tile[2:0]==7 ? SaveMask : End; end
      SaveMask: begin
        if (tile==127 && row+8'd1==rows) begin drain_row<=0; state<=MaskCmd; end
        else state<=End;
      end
      MaskCmd: if (cmd_ready) begin drain_index<=0; state<=MaskRead; end
      MaskRead: state<=MaskWord;
      MaskWord: if (put_ready) begin
        drain_index<=drain_index+1'b1; state<=drain_index==15 ? CountWord : MaskRead;
      end
      CountWord: if (put_ready) state<=MaskDone;
      MaskDone: if (end_valid) begin
        failed<=end_error;
        if (!end_error && drain_row+8'd1<rows) begin drain_row<=drain_row+1'b1; state<=MaskCmd; end
        else state<=End;
      end
      SkipCmd: if (cmd_ready) begin beat<=0; state<=SkipWords; end
      SkipWords: if (read_valid) begin residual[128*beat[1:0]+:128]<=read_data; beat<=beat+1'b1; if (beat==3) state<=SkipDone; end
      SkipDone: if (end_valid) begin
        failed<=end_error; final_in<=0; final_out<=0; state<=end_error ? End : FinalWords;
      end
      WaitCached: if (cached) begin
        residual<=cached_data; failed<=cached_bad; final_cmd_sent<=0;
        final_in<=0; final_out<=0; state<=cached_bad ? End : FinalWords;
      end
      FinalWords: begin
        if (final_in<16 && f_in_ready) final_in<=final_in+1'b1;
        if (f_out_valid) begin
          merged[32*final_out[3:0]+:32]<=f_data; final_out<=final_out+1'b1;
        end
        if (cmd_valid && cmd_ready) final_cmd_sent<=1;
        if (put_valid && put_ready) begin
          beat<=beat+1'b1;
          if (beat==3) state<=RawDone;
        end
      end
      End: state<=Idle;
      default: state<=Idle;
    endcase
  end
endmodule

// One read-only 64-byte lookahead. The cursor follows the frozen actor's
// page, output tile, row order. No projection data is speculated.
module sanm_ffn_residual_ahead (
    input logic clk, rst_n, page_start, cancel,
    input logic [7:0] first_row, page_end,
    input logic [31:0] epoch, base,
    output logic cmd, input logic cmd_ready, output logic [31:0] address,
    input logic valid, last, data_error, input logic [127:0] data,
    output logic ready, input logic response, response_error, output logic response_ready,
    output logic available, outstanding, bad,
    output logic [7:0] row, tile, output logic [31:0] generation,
    output logic [511:0] payload, input logic take
);
    typedef enum logic [2:0] {Idle, Command, Data, Response, Full} state_t;
    state_t state;
    logic [1:0] beat;
    assign cmd = state == Command;
    assign address = base + {13'b0, row, tile[4:0], 6'b0};
    assign ready = state == Data;
    assign response_ready = state == Response || (state == Data && response_error);
    assign available = state == Full;
    // A presented command is held to acceptance, even if a different port fails.
    assign outstanding = state inside {Command, Data, Response};
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state <= Idle;
            bad <= 0;
            beat <= 0;
        end else case (state)
            Idle: if (page_start && !cancel) begin
                row <= first_row;
                tile <= 0;
                generation <= epoch;
                beat <= 0;
                bad <= 0;
                state <= Command;
            end
            Command: if (cmd_ready) state <= Data;
            Data: if (response && response_error) begin
                bad <= 1;
                state <= cancel ? Idle : Full;
            end else if (valid) begin
                payload[128*beat+:128] <= data;
                bad <= bad || data_error || (last != (beat == 3));
                beat <= beat + 1'b1;
                if (last) state <= Response;
            end
            Response: if (response) begin
                bad <= bad || response_error;
                state <= cancel ? Idle : Full;
            end
            Full: if (cancel || take) begin
                if (cancel || bad || (row + 1 == page_end && tile == 31))
                    state <= Idle;
                else begin
                    if (row + 1 == page_end) begin row <= first_row; tile <= tile + 1'b1; end
                    else row <= row + 1'b1;
                    beat <= 0;
                    bad <= 0;
                    state <= Command;
                end
            end
            default: state <= Idle;
        endcase
    end
endmodule
