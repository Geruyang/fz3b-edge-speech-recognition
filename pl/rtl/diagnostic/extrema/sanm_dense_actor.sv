module sanm_dense_actor #(
  parameter int VARIANT=0,
  localparam int PAIRS=VARIANT==2 ? 9 : 8,
  localparam int LANES=2*PAIRS, RET_ROWS=PAIRS==8 ? 4 : 6
) (
  `include "ctc_dense_ports.svh"
  input logic clk,rst_n,
  input logic cfg_valid, output logic cfg_ready,
  input logic [1:0] cfg_stage, input logic [31:0] cfg_epoch,
  input logic [7:0] cfg_rows,cfg_valid_rows, input logic [9:0] cfg_input_width,
  input logic [31:0] cfg_src_base,cfg_dst_base,cfg_weight_base,cfg_sum_base,cfg_bias_base,
  input logic [31:0] cfg_mask_base,cfg_payload_base,cfg_skip_base,
  input logic [31:0] cfg_weight_scale,cfg_range_lo,cfg_range_hi, input logic [7:0] cfg_weight_zero,
  output logic done_valid,input logic done_ready,output logic done_error,
  output logic [31:0] done_lo,done_hi,
  output logic ticket_valid,input logic ticket_ready,
  output logic [31:0] ticket_epoch,output logic [3:0] ticket_plane,output logic [31:0] ticket_absmax,
  output logic v_valid,input logic v_ready,output logic [511:0] v_data,
  output logic progress,matrix_issue,output logic [8:0] matrix_used, output logic [1:0] wr_row_mode,
  `include "actor_mem_ports.svh"
);
  import sanm_dense_math_pkg::*;
  typedef enum logic [5:0] {
    Idle, CheckGeometry,SubReq,SubRsp,ScaleReq,ScaleRsp,ZeroReq,ZeroRsp,ProductReq,ProductRsp,
    QuantCfg,QuantWait,LoadStart,Loading,ScanStart,Scanning,SumCmd,SumWords,SumDone,BiasCmd,BiasWords,BiasDone,
    RestoreWait,Storing,BatchCmd,BatchRun,
    TileEnd,ExtentCmd,ExtentData,ExtentDone,Ticket,NextTile,Complete
  } state_t;
  state_t state;
  logic [1:0] stage;
  logic [7:0] rows,az,wz;
  logic [11:0] inputs,outputs;
  logic [31:0] epoch,src,dst,weights_base,sum_base,bias_base,mask_base,payload_base,skip_base;
  logic [31:0] wscale,lo,hi,delta,scale,product,plane_max,expand_max;
  logic [7:0] ordinal,page_first,page_rows,consumer_row,tile;
  logic [3:0] plane;
  logic failure;
  function automatic logic [7:0] physical_tile(input logic [7:0] ord,input logic [1:0] op);
    logic [3:0] group8;
    group8=ord[6:3];
    if (op==0) return (8'(group8%3)<<5)+(8'(group8/3)<<3)+{5'b0,ord[2:0]};
    return ord;
  endfunction
  assign tile=physical_tile(ordinal,stage);
  assign plane=tile[6:3];
  localparam int CAP=VARIANT==2 ? 108 : 96;
  function automatic logic [7:0] capacity(input logic [7:0] remaining,input logic [1:0] op);
    return op==3 && remaining>CAP ? 8'(CAP) : remaining;
  endfunction
  logic [7:0] page_end;
  assign page_end=page_first+page_rows;
  typedef enum logic [1:0] {ProducerIdle, ProducerWeight, ProducerCommand, ProducerReturns} producer_t;
  producer_t producer;
  logic [7:0] prod_ord,prod_first,prod_tile;
  logic [3:0] prod_group;
  assign prod_tile=physical_tile(prod_ord,stage);
  assign cfg_ready=state==Idle && !ctc_owner;
  assign done_error=failure;
  assign ticket_valid=state==Ticket;
  assign ticket_epoch=epoch;
  assign ticket_plane=VARIANT==0 ? (plane-4'd8) : plane;
  assign ticket_absmax=plane_max;
  logic [127:0] io_read,io_put;
  logic [15:0][31:0] biases,adjustments;
  logic [4:0] pword;
  logic corrections_ready;

  // Single-owner memory transfers on parameter, activation, scratch, residual and result ports.
  logic io_cmd,io_cmd_ready,io_write,io_rvalid,io_rready,io_wvalid,io_wready,io_done,io_ack,io_error,io_early_fault;
  logic [2:0] io_port;
  logic [31:0] io_address;
  logic [15:0] io_count;
  logic [6:0] primary_rcmd,primary_rready,primary_rdone;
  logic [6:0][31:0] primary_addr;
  logic [6:0][15:0] primary_beats;
  sanm_dense_xfer port_mux(.clk,.rst_n,.cmd_valid(io_cmd),.cmd_ready(io_cmd_ready),.cmd_write(io_write),
    .cmd_port(io_port),.cmd_addr(io_address),.cmd_beats(io_count),.data_valid(io_rvalid),.data_ready(io_rready),
    .data_read(io_read),.put_valid(io_wvalid),.put_ready(io_wready),.data_write(io_put),
    .done_valid(io_done),.done_ready(io_ack),.done_error(io_error),.early_fault(io_early_fault),
    .rd_cmd_valid(primary_rcmd),.rd_cmd_ready,.rd_addr(primary_addr),.rd_beats(primary_beats),
    .rd_valid,.rd_ready(primary_rready),.rd_data,.rd_last,.rd_error,.rd_done_valid,.rd_done_ready(primary_rdone),
    .rd_done_error,.wr_cmd_valid,.wr_cmd_ready,.wr_addr,.wr_beats,.wr_valid,.wr_ready,.wr_data,.wr_strb,.wr_last,
    .wr_done_valid,.wr_done_ready,.wr_done_error);
  // Sum and bias transfers always use P2. Keep its column word independent
  // of the generic seven-port read mux and retain its transaction checks.
  wire parameter_beat=rd_valid[2] && rd_ready[2];
  wire clear_correction=state==Complete || io_early_fault || (state==SumDone && io_done && io_error)
                        || (state==SumCmd && io_cmd_ready);
  sanm_dense_column_adjust column_adjust (
    .clk,.rst_n,.geometry_valid(state==CheckGeometry),.features(inputs),.weight_zero(wz),
    .flush(clear_correction),.activation_zero(az),
    .s_valid(state==SumWords && parameter_beat && !rd_error[2] && (rd_last[2]==(pword==15))),
    .s_column(pword[3:0]),.s_sum(rd_data[2][31:0]),
    .adjustments,.complete(corrections_ready));

  logic residual_cmd,residual_ready,residual_ack,residual_take,residual_valid;
  logic residual_inflight,residual_bad;
  logic residual_mismatch;
  logic [31:0] residual_addr,residual_epoch;
  logic [7:0] residual_row,residual_tile;
  logic [511:0] residual_data;
  logic w_cmd,w_ready,w_ack;
  logic [31:0] w_addr;
  logic [7:0] w_len;
  always_comb begin
    rd_cmd_valid=primary_rcmd; rd_ready=primary_rready; rd_done_ready=primary_rdone;
    rd_addr=primary_addr; rd_beats=primary_beats;
    rd_cmd_valid[1]=w_cmd; rd_addr[1]=w_addr; rd_beats[1]=16'(w_len)+1'b1;
    if (stage==3) begin
      rd_cmd_valid[5]=residual_cmd; rd_addr[5]=residual_addr; rd_beats[5]=4;
      rd_ready[5]=residual_ready; rd_done_ready[5]=residual_ack;
    end
    rd_ready[1]=w_ready; rd_done_ready[1]=w_ack;
  end
  logic pref_valid,pref_ready,pref_bank,pref_busy,pref_fault,w_done,w_error,active_bank;
  logic [1:0] cache_valid;
  logic [7:0] bank_tag[2],filling_tag,pref_tag;
  logic filling_bank,have_tile,has_next;
  logic fetch,fetch_ready,first_available,raw_queue_ready;
  logic [10:0] fetch_low,fetch_high;
  logic [127:0] low_weights,high_weights;
  logic [31:0] pref_address;
  logic pref_available,geometry_ok,page_start;
  assign has_next={4'b0,ordinal}+12'd1<(outputs>>4);
  assign have_tile=cache_valid[prod_ord[0]] && bank_tag[prod_ord[0]]==prod_tile;
  assign first_available=have_tile || (pref_busy && filling_bank==prod_ord[0] && filling_tag==prod_tile && !pref_fault);
  assign pref_valid=producer!=ProducerIdle && state!=Complete && !pref_busy && !pref_fault && pref_available;
  sanm_dense_weight_cursor address_cursor(.clk,.rst_n,.page_start,.take(pref_valid && pref_ready),
    .stage,.features(inputs),.base(weights_base),.compute_ordinal(prod_ord),.geometry_ok,
    .available(pref_available),.bank(pref_bank),.tag(pref_tag),.address(pref_address));
  logic [1:0] native_loaded;
  logic [10:0] linear_k;
  logic linear_pair;
  sanm_dense_weight_cache #(.SPLIT_INDEX(1'b1)) prefetch(.clk,.rst_n,.fill_valid(pref_valid),.fill_ready(pref_ready),.fill_bank(pref_bank),
    .fill_byte_base(pref_address),.fill_inputs(inputs),.rd_cmd_valid(w_cmd),.rd_cmd_ready(rd_cmd_ready[1]),
    .rd_cmd_addr(w_addr),.rd_cmd_len_m1(w_len),.rd_data_valid(rd_valid[1]),.rd_data_ready(w_ready),.rd_data(rd_data[1]),
    .rd_data_last(rd_last[1]),.rd_data_error(rd_error[1]),.rd_done_valid(rd_done_valid[1]),.rd_done_error(rd_done_error[1]),
    .rd_done_ready(w_ack),.completion_valid(w_done),.completion_ready(1'b1),.completion_error(w_error),.bank_loaded(native_loaded),
    .fetch_valid(fetch),.fetch_bank(active_bank),.first_group(prod_group==0),.fetch_ready,
    .fetch_low(linear_k),.fetch_high(linear_k),.linear_pair,
    .indexed_low(fetch_low),.indexed_high(fetch_high),.weights_low(low_weights),.weights_high(high_weights));
  always_ff @(posedge clk) begin
    if (!rst_n || (cfg_valid && cfg_ready)) begin pref_busy<=0; pref_fault<=0; cache_valid<=0; end
    else begin
      if (page_start) cache_valid<=0;
      if (pref_ready && pref_valid) begin
        filling_tag<=pref_tag; filling_bank<=pref_bank; cache_valid[pref_bank]<=0; pref_busy<=1;
      end
      if (w_done) begin
        pref_busy<=0; bank_tag[filling_bank]<=filling_tag; cache_valid[filling_bank]<=!w_error;
        pref_fault<=pref_fault || w_error;
      end
    end
  end
  assign done_valid=state==Complete && !pref_busy && !residual_inflight;

  logic fvalid,fready,fout,faccept;
  logic [3:0] fop;
  logic [31:0] fa,fb,fresult;
  logic lcmd,lmask,lrready,lend_ready,lcode,ldone,lfault,quant_ready,quant_done;
  logic [31:0] laddr,lcodes;
  logic [15:0] lbeats;
  logic [7:0] lrow;
  logic [10:0] lchannel;
  sanm_dense_load loader(.clk,.rst_n,.start(state==LoadStart),.compressed(stage==3 && VARIANT!=0),
    .quant_cfg_valid(state==QuantCfg),.quant_cfg_ready(quant_ready),.quant_cfg_done(quant_done),.first_row(page_first),.row_count(page_rows),.features(inputs),
    .src_base(stage==3 ? payload_base : src),.mask_base,.payload_base,.scale,.zero_point(az),
    .cmd_valid(lcmd),.cmd_ready(state==Loading && io_cmd_ready),.use_mask(lmask),.cmd_addr(laddr),.cmd_beats(lbeats),
    .read_valid(state==Loading && io_rvalid),.read_ready(lrready),.read_data(io_read),.end_valid(state==Loading && io_done),
    .end_ready(lend_ready),.end_error(io_error),.code_valid(lcode),.local_row(lrow),.channel(lchannel),
    .codes(lcodes),.finished(ldone),.failed(lfault));
  always_comb begin
    fvalid=1; fop=3; fa=0; fb=scale; faccept=0;
    case (state)
      SubReq: begin fop=1; fa=hi; fb=lo; end
      ScaleReq: begin fa=delta; fb=32'h437f0000; end
      ZeroReq: begin fa={~lo[31],lo[30:0]}; fb=scale; end
      ProductReq: begin fop=2; fa=scale; fb=wscale; end

      SubRsp,ScaleRsp,ZeroRsp,ProductRsp: begin fvalid=0; faccept=1; end
      default: fvalid=0;
    endcase
  end
  sanm_fp_lane #(.OP_MASK(10'h00e)) quant_fp(.clk,.rst_n,.s_valid(fvalid),.s_ready(fready),.s_op(fop),
    .s_a(fa),.s_b(fb),.m_valid(fout),.m_ready(faccept),.m_data(fresult));

  logic scan_done,mready,rvalid,rready,rlast,tile_progress,queue_progress;
  logic [LANES-1:0] mask;
  for (genvar l=0;l<LANES;l++) assign mask[l]=9'(prod_first)+9'(l)<9'(page_end);
  logic [RET_ROWS*432-1:0] returned;
  logic [RET_ROWS-1:0] rmask;
  logic [1:0] rphase;
  logic [15:0] rtag;
  logic [18:0] row_total;
  logic [431:0] queued_dots;
  logic [7:0] queued_tile,queued_row;
  logic queued_valid,queue_pop,should_scan;
  logic restore_ready,restored,restore_progress,feed_rows,feed_match;
  logic [7:0] feed_row;
  // Any encoder row accepted by restore already satisfies queued_row==feed_row.
  // Address the page-sum RAM from this local cursor while the tag check runs.
  logic [7:0] feed_page_row;
  logic [15:0] restored_tag;
  logic burst_rows,batch_ready,batch_v_valid,batch_w_valid,batch_empty,batch_closed;
  logic sink_ready,sink_take,matching_output;
  logic [127:0] batch_word;
  logic [511:0] batch_v_data;
  assign burst_rows=stage==0 || (stage==2 && VARIANT==0);
  // Mode 3 has the same QKV stride as mode 1. A V row must be
  // buffered before its first AW can occupy the shared write channel.
  wire [1:0] batch_write_mode=stage!=0 ? 2'd2 : tile>=64 ? 2'd3 : 2'd1;
  assign wr_row_mode=(state==BatchRun && wr_cmd_valid[6]) ? batch_write_mode : 2'd0;
  assign matching_output=restored_tag=={consumer_row,tile};
  assign sink_ready=state==RestoreWait || (state==BatchRun && !batch_closed && batch_ready);
  assign sink_take=restored && sink_ready;
  assign v_valid=batch_v_valid;
  assign v_data=batch_v_data;
  logic [511:0] restored_row;
  logic [31:0] row_max;
  assign feed_match=queued_row==feed_row && queued_tile==tile;
  assign queue_pop=feed_rows && restore_ready && feed_match;
  // Column adjustments and biases stay stable for an entire output tile.
  // The read cursor advances on restore admission independently of DDR B.
  always_ff @(posedge clk) begin
    if (!rst_n || state==Complete) feed_rows<=0;
    else if (state==BiasDone && io_done && io_ack && !io_error) begin
      feed_rows<=1; feed_row<=page_first; feed_page_row<=0;
    end else if (queued_valid && queue_pop) begin
      feed_row<=feed_row+1'b1; feed_page_row<=feed_page_row+1'b1;
      if (feed_row+8'd1==page_end) feed_rows<=0;
    end
  end
  assign should_scan=stage==3 && az==0;
  assign page_start=(state==Loading && ldone && !lfault && !should_scan) || (state==Scanning && scan_done);
  assign active_bank=prod_ord[0];
  always_ff @(posedge clk) begin
    if (!rst_n || state==Complete) producer<=ProducerIdle;
    else if (page_start) begin
      prod_ord<=0; prod_group<=0; prod_first<=page_first; producer<=ProducerWeight;
    end else case (producer)
      ProducerWeight: if (first_available) producer<=ProducerCommand;
      ProducerCommand: if (mready) producer<=ProducerReturns;
      ProducerReturns: if (rvalid && rready && rlast) begin
        if (9'(prod_first)+9'(LANES)<9'(page_end)) begin
          prod_first<=prod_first+8'(LANES); prod_group<=prod_group+1'b1; producer<=ProducerCommand;
        end else if ({4'b0,prod_ord}+12'd1<(outputs>>4)) begin
          prod_ord<=prod_ord+1'b1; prod_group<=0; prod_first<=page_first; producer<=ProducerWeight;
        end else producer<=ProducerIdle;
      end
      default: ;
    endcase
  end
  // The layer engine holds ctc_owner for the entire tail job. The actor
  // accepts the new owner only at Idle, after the previous writer drained.
  wire select_ctc = ctc_owner && state == Idle;
  wire tail_live = select_ctc && !ctc_flush;
  logic previous_ctc;
  always_ff @(posedge clk)
    if (!rst_n) previous_ctc <= 1'b0;
    else previous_ctc <= select_ctc;
  wire tile_flush = (state == Complete && failure) ||
                    (select_ctc && ctc_flush) || (previous_ctc && !select_ctc);

  logic page_store;
  logic [7:0] page_store_row, loaded_rows;
  logic [8:0] page_store_channel;
  logic [31:0] page_store_codes;
  sanm_ctc_page_load page_load (
    .clk,.rst_n,.ctc_owner(select_ctc),.begin_fill(ctc_begin_fill),.abort_fill(ctc_flush),
    .rows(ctc_rows),.beat_valid(ctc_beat_valid),.beat_ready(ctc_beat_ready),
    .beat_last(ctc_beat_last),.beat_data(ctc_beat_data),.loaded(ctc_loaded),.fault(ctc_page_fault),
    .store_fire(page_store),.num_rows(loaded_rows),.write_row(page_store_row),
    .channel(page_store_channel),.codes(page_store_codes));

  // The native page has a single asynchronous sum port. Read all sixteen
  // sums, one per clock, during the 512-cycle dot product of the same group.
  logic [3:0] read_group, sum_lane;
  logic sum_active;
  logic [18:0] ctc_sums[16];
  wire ctc_start = tail_live && ctc_loaded && ctc_tile_valid;
  wire ctc_admitted = ctc_start && mready;
  // A CTC tile occupies the matrix for 512 issues. Its 16 sum writes
  // complete before another command can be accepted. Use the registered
  // scan window directly, with immediate suppression on reset or abort.
  always_ff @(posedge clk) begin
    if (rst_n && tail_live && sum_active)
      ctc_sums[sum_lane] <= row_total;
  end
  always_ff @(posedge clk) begin
    if (!rst_n || !tail_live) sum_active <= 1'b0;
    else if (ctc_admitted) begin
      read_group <= ctc_row_group;
      sum_lane <= 4'd0;
      sum_active <= 1'b1;
    end else if (sum_active) begin
      sum_lane <= sum_lane + 1'b1;
      if (sum_lane == 15) sum_active <= 1'b0;
    end
  end

  wire shared_fetch;
  assign fetch = shared_fetch && !select_ctc;
  assign ctc_weight_re = shared_fetch && tail_live;
  assign ctc_weight_addr = fetch_low[8:0];
  assign ctc_tile_ready = tail_live && ctc_loaded && mready;
  assign ctc_phase_valid = tail_live && rvalid;
  assign ctc_phase_last = rlast;
  assign ctc_phase_mask = rmask;
  assign ctc_phase_row = {read_group,rphase,2'b00};
  assign ctc_phase_dots = returned;
  for (genvar lane=0; lane<4; ++lane) begin: phase_sums
    assign ctc_phase_sums[lane] = ctc_sums[{rphase,2'(lane)}];
  end

  // At owner handoff, the first CTC word still needs to enter the page
  // loader, and an encoder start still needs configuration. The registered
  // owner is therefore current before the first RAM access or tile command.
  sanm_dense_tile #(.ROW_PAIRS(PAIRS),.RET_ROWS(RET_ROWS),.EXCLUSIVE_FILL(1'b1)) matrix_path (
    .clk,.rst_n,.flush(tile_flush),.features(previous_ctc ? 12'd512 : inputs),
    .page_rows(select_ctc ? loaded_rows : page_rows),
    .store(select_ctc ? page_store : lcode && state==Loading),
    .local_row(select_ctc ? page_store_row : lrow),
    .channel(select_ctc ? {2'b0,page_store_channel} : lchannel),
    .codes(select_ctc ? page_store_codes : lcodes),
    .sum_read_row(select_ctc ? {read_group,sum_lane} : feed_page_row),.row_sum(row_total),
    .scan_start(state==ScanStart),.scan_done,.sparse(!previous_ctc && should_scan),
    .row_mask(select_ctc ? ctc_row_mask : mask),
    .cache_group(previous_ctc ? read_group : prod_group),
    .start_valid(select_ctc ? ctc_start : producer==ProducerCommand),.start_ready(mready),
    .tag(select_ctc ? 16'b0 : {prod_first,prod_tile}),.fetch(shared_fetch),
    .fetch_ready(select_ctc ? ctc_loaded : fetch_ready),.fetch_low,.fetch_high,.linear_k,.linear_pair,
    .weight_low(select_ctc ? ctc_weight_data : low_weights),
    .weight_high(select_ctc ? ctc_weight_data : high_weights),
    .ret_valid(rvalid),.ret_ready(rready),.totals(returned),.ret_mask(rmask),.ret_phase(rphase),
    .ret_tag(rtag),.ret_last(rlast),.issue_fire(matrix_issue),.issue_mac_slots(matrix_used),
    .local_progress(tile_progress));
  assign rready = select_ctc ? tail_live && ctc_phase_ready : raw_queue_ready && have_tile;

  sanm_dense_retire #(.VARIANT(VARIANT),.GROUP_ROWS(RET_ROWS)) retirement (
    .clk,.rst_n,.flush(state==Complete && failure),.s_valid(!select_ctc && rvalid && have_tile),.s_ready(raw_queue_ready),.s_dots(returned),
    .s_mask(rmask),.s_phase(rphase),.s_tag(rtag),.m_valid(queued_valid),.m_ready(queue_pop),
    .m_dots(queued_dots),.m_row(queued_row),.m_tile(queued_tile),.advance(queue_progress));
  // This epoch is local to the physical restore pipeline. Owner changes are
  // ordered by completion of the job; software epochs remain with the job FSM.
  logic lease_active, lease_owner;
  logic [31:0] lease_epoch;
  logic [2:0] restore_pending;
  wire switch_owner = lease_active && (lease_owner != select_ctc);
  wire owner_lost_inflight = switch_owner && restore_pending != 0;
  wire claim = !lease_active && !(select_ctc && ctc_flush) &&
               !(state==Complete && failure);
  vflow_restore_share #(.SHARED(1'b1),.LOCAL_COMMANDS(1'b1)) shared_restore (
    .clk,.rst_n,.cmd_valid(claim || switch_owner),.cmd_owner(claim ? select_ctc : lease_owner),
    .cmd_op(claim ? 2'd0 : owner_lost_inflight ? 2'd2 : 2'd1),
    .cmd_epoch(lease_epoch),
    .cmd_ok(),.cmd_reject(),.lease_active,.lease_owner,.draining(),.lease_epoch,
    .pending(restore_pending),.lease_done(),.lease_abort(),
    .enc_s_valid(feed_rows && queued_valid && feed_match),.enc_flush(state==Complete && failure),
    .enc_do_relu(stage==2),.enc_s_ready(restore_ready),.enc_s_bad(),.enc_s_epoch(lease_epoch),
    .enc_dots(queued_dots),.enc_correction(adjustments),.enc_bias(biases),
    .enc_row_sum(row_total),.enc_weight_zero(wz),.enc_product_scale(product),
    .enc_s_tag({queued_row,queued_tile}),.enc_m_valid(restored),.enc_progress(restore_progress),
    .enc_m_ready(sink_ready),.enc_m_data(restored_row),.enc_absolute_max(row_max),.enc_m_tag(restored_tag),
    .ctc_s_valid(ctc_s_valid && select_ctc),.ctc_flush(ctc_flush && select_ctc),
    .ctc_s_ready,.ctc_s_bad(),.ctc_s_epoch(lease_epoch),
    .ctc_dots,.ctc_correction,.ctc_bias,.ctc_row_sum,.ctc_weight_zero,.ctc_product_scale,
    .ctc_s_tag,.ctc_m_valid,.ctc_m_ready,.ctc_m_data,.ctc_m_tag);

  logic qkv_extent_empty;
  logic clear_qkv_extent;
  assign clear_qkv_extent = (state==Idle && cfg_valid) || (state==Ticket && ticket_ready) ||
    (state==ExtentDone && io_done && !io_error && VARIANT==0 && plane<8);
  sanm_qkv_write_extrema qkv_extent (
    .clk,.rst_n,.clear(clear_qkv_extent),
    .accepted(state==BatchRun && stage==0 && io_wvalid && io_wready),
    .words(io_put),.empty(qkv_extent_empty),.absolute_max(plane_max));
  sanm_dense_rowbatch raw_writer(.clk,.rst_n,.clear(state==Complete),
    .forward_v(stage==0 && tile>=64),.s_valid(state==BatchRun && !batch_closed && restored && matching_output),
    .s_ready(batch_ready),.s_data(restored_row),.w_valid(batch_w_valid),.w_ready(state==BatchRun && io_wready),
    .w_data(batch_word),.v_valid(batch_v_valid),.v_ready,.v_data(batch_v_data),.empty(batch_empty));
  logic scmd,swrite,swvalid,srready,sack,sdone,serror,store_progress,range_valid;
  logic [2:0] sport;
  logic [31:0] saddr,final_min,final_max;
  logic [15:0] scount;
  logic [127:0] sdata;
  assign residual_mismatch = residual_row!=consumer_row || residual_tile!=tile || residual_epoch!=epoch;
  sanm_ffn_residual_ahead residual_cache (
    .clk,.rst_n,.page_start(page_start && stage==3),.cancel(state==Complete || (residual_take && residual_mismatch)),
    .first_row(page_first),.page_end,.epoch,.base(skip_base),
    .cmd(residual_cmd),.cmd_ready(rd_cmd_ready[5]),.address(residual_addr),
    .valid(rd_valid[5]),.last(rd_last[5]),.data_error(rd_error[5]),.data(rd_data[5]),
    .ready(residual_ready),.response(rd_done_valid[5]),.response_error(rd_done_error[5]),
    .response_ready(residual_ack),.available(residual_valid),.outstanding(residual_inflight),
    .bad(residual_bad),.row(residual_row),.tile(residual_tile),.generation(residual_epoch),
    .payload(residual_data),.take(residual_take));
  sanm_dense_store #(.VARIANT(VARIANT)) store_unit(.clk,.rst_n(rst_n && !(state==Complete && failure)),.start(state==RestoreWait && restored && restored_tag=={consumer_row,tile}),
    .cached(residual_valid),.cached_data(residual_data),.take_cached(residual_take),
    .cached_bad(residual_bad || residual_mismatch),
    .stage,.row(consumer_row),.tile,.rows,.outputs,.dst_base(dst),.mask_base,.payload_base,.skip_base,
    .first_output(tile==0 && consumer_row==0),.last_output(tile==31 && consumer_row==rows-1'b1),.packet(restored_row),
    .cmd_valid(scmd),.cmd_write(swrite),.cmd_ready(state==Storing && io_cmd_ready),.cmd_port(sport),.cmd_addr(saddr),.cmd_beats(scount),
    .put_valid(swvalid),.put_ready(state==Storing && io_wready),.put_data(sdata),
    .read_valid(state==Storing && io_rvalid),.read_ready(srready),.read_data(io_read),
    .end_valid(state==Storing && io_done),.end_ready(sack),.end_error(io_error),
    .final_range_valid(range_valid),.final_range_ready(1'b1),.final_lo(final_min),.final_hi(final_max),
    .finished(sdone),.failed(serror),.progress(store_progress));
  always_comb begin
    io_cmd=0; io_write=0; io_rready=0; io_wvalid=0; io_ack=0; io_put='0;
    io_address='0; io_count='0; io_port=2;
    case (state)
      Loading: begin io_cmd=lcmd; io_address=laddr; io_count=lbeats;
        io_port=lmask ? 3'd3 : (stage==1 ? 3'd5 : 3'd6); io_rready=lrready; io_ack=lend_ready; end
      SumCmd,BiasCmd: begin io_cmd=1; io_port=2; io_count=16;
        io_address=(state==SumCmd ? sum_base : bias_base)+(32'(tile)<<6); end
      SumWords,BiasWords: io_rready=1;
      SumDone,ExtentDone: io_ack=1;
      BiasDone: io_ack=io_error || corrections_ready;
      Storing: begin io_cmd=scmd; io_write=swrite; io_port=sport; io_address=saddr; io_count=scount;
        io_rready=srready; io_wvalid=swvalid; io_put=sdata; io_ack=sack; end
      BatchCmd: begin
        io_cmd=1; io_write=1; io_port=6; io_count=16'(page_rows)<<2;
        io_address=(stage==0 ? dst : payload_base)+(32'(tile)<<6);
      end
      BatchRun: begin
        io_wvalid=batch_w_valid; io_put=batch_word; io_ack=batch_empty && batch_closed;
      end
      ExtentCmd: begin io_cmd=1; io_port=3; io_count=1; io_write=1;
        io_address=mask_base+32'd1179648+(32'(plane)<<2); end
      ExtentData: begin io_wvalid=1; io_put={96'b0,plane_max}; end
      default: ;
    endcase
  end
  assign progress=matrix_issue || tile_progress || store_progress || restore_progress ||
    (fvalid && fready) || (fout && faccept) || (ticket_valid && ticket_ready) || (v_valid && v_ready) ||
    |(rd_cmd_valid & rd_cmd_ready) || |(rd_valid & rd_ready) || |(rd_done_valid & rd_done_ready) ||
    |(wr_cmd_valid & wr_cmd_ready) || |(wr_valid & wr_ready) || |(wr_done_valid & wr_done_ready) ||
    queue_progress;

  always_ff @(posedge clk) begin
    if (!rst_n) begin state<=Idle; failure<=0; batch_closed<=0; end
    else begin
      if (sink_take && matching_output) begin
        if (stage==2 && row_max>expand_max) expand_max<=row_max;
      end
      if (range_valid) begin done_lo<=final_min; done_hi<=final_max; end
      case (state)
        Idle: if (cfg_valid && cfg_ready) begin
          stage<=cfg_stage; rows<=cfg_rows; epoch<=cfg_epoch; inputs<=input_features(cfg_stage,cfg_input_width);
          outputs<=output_features(cfg_stage); src<=cfg_src_base; dst<=cfg_dst_base; weights_base<=cfg_weight_base;
          sum_base<=cfg_sum_base; bias_base<=cfg_bias_base; mask_base<=cfg_mask_base; skip_base<=cfg_skip_base;
          payload_base<=cfg_payload_base; wz<=cfg_weight_zero; wscale<=cfg_weight_scale;
          lo<=cfg_range_lo; hi<=cfg_range_hi; ordinal<=0; page_first<=0; consumer_row<=0; page_rows<=capacity(cfg_rows,cfg_stage);
          expand_max<=0; done_lo<=0; done_hi<=0; failure<=0;
          if (cfg_rows==0 || cfg_rows>192 || cfg_valid_rows==0 || cfg_valid_rows>cfg_rows ||
              !(cfg_input_width inside {10'd512,10'd560})) begin failure<=1; state<=Complete; end
          else state<=CheckGeometry;
        end
        CheckGeometry: begin
          if (!geometry_ok) begin failure<=1; state<=Complete; end
          else if (hi[30:0]==0 && lo[30:0]==0) begin scale<=32'h3f800000; az<=0; state<=ProductReq; end
          else state<=SubReq;
        end
        SubReq: if (fready) state<=SubRsp;
        SubRsp: if (fout) begin delta<=fresult; state<=ScaleReq; end
        ScaleReq: if (fready) state<=ScaleRsp;
        ScaleRsp: if (fout) begin scale<=fresult; state<=ZeroReq; end
        ZeroReq: if (fready) state<=ZeroRsp;
        ZeroRsp: if (fout) begin az<=activation_code(fresult,0); state<=ProductReq; end
        ProductReq: if (fready) state<=ProductRsp;
        ProductRsp: if (fout) begin product<=fresult; state<=QuantCfg; end
        QuantCfg: if (quant_ready) state<=QuantWait;
        QuantWait: if (quant_done) state<=LoadStart;
        LoadStart: state<=Loading;
        Loading: if (ldone) begin
          if (lfault) begin failure<=1; state<=Complete; end
          else state<=should_scan ? ScanStart : SumCmd;
        end
        ScanStart: state<=Scanning;
        Scanning: if (scan_done) state<=SumCmd;
        SumCmd: if (io_cmd_ready) begin pword<=0; state<=SumWords; end
        SumWords: if (parameter_beat) begin
          pword<=pword+1'b1;
          if (rd_last[2]) state<=SumDone;
        end
        SumDone: if (io_done) begin failure<=io_error; state<=io_error ? Complete : BiasCmd; end
        BiasCmd: if (io_cmd_ready) begin pword<=0; state<=BiasWords; end
        BiasWords: if (parameter_beat) begin
          biases[pword[3:0]]<=rd_data[2][31:0]; pword<=pword+1'b1;
          if (rd_last[2]) state<=BiasDone;
        end
        BiasDone: if (io_done && io_ack) begin
          failure<=io_error; batch_closed<=0;
          state<=io_error ? Complete : (burst_rows ? BatchCmd : RestoreWait);
        end
        BatchCmd: if (io_cmd_ready) state<=BatchRun;
        BatchRun: begin
          if (sink_take) begin
            if (consumer_row+8'd1==page_end) batch_closed<=1;
            else consumer_row<=consumer_row+1'b1;
          end
          if (io_done && io_ack) begin failure<=io_error; state<=io_error ? Complete : TileEnd; end
          if (pref_fault || (feed_rows && queued_valid && !feed_match) ||
              (restored && !batch_closed && !matching_output)) begin failure<=1; state<=Complete; end
        end
        RestoreWait: if (pref_fault || (feed_rows && queued_valid && !feed_match) ||
                         (restored && restored_tag!={consumer_row,tile})) begin
          failure<=1; state<=Complete;
        end else if (restored) begin
          state<=Storing;
        end
        Storing: if (sdone) begin
          if (serror) begin failure<=1; state<=Complete; end
          else if (consumer_row+8'd1<page_end) begin consumer_row<=consumer_row+1'b1; state<=RestoreWait; end
          else state<=TileEnd;
        end
        TileEnd: if (stage!=0 || tile[2:0]!=7) state<=NextTile;
          else if (qkv_extent_empty) state<=ExtentCmd;
        ExtentCmd: if (io_cmd_ready) state<=ExtentData;
        ExtentData: if (io_wready) state<=ExtentDone;
        ExtentDone: if (io_done) begin
          if (io_error) begin failure<=1; state<=Complete; end
          else if (VARIANT!=0 || plane>=8) state<=Ticket;
          else state<=NextTile;
        end
        Ticket: if (ticket_ready) state<=NextTile;
        NextTile: if (has_next) begin
          ordinal<=ordinal+1'b1; consumer_row<=page_first; state<=SumCmd;
        end else if (page_end<rows) begin
          page_first<=page_end; page_rows<=capacity(rows-page_end,stage); consumer_row<=page_end;
          ordinal<=0; state<=LoadStart;
        end else begin if (stage==2) done_hi<=expand_max; state<=Complete; end
        Complete: if (done_valid && done_ready) state<=Idle;
        default: state<=Idle;
      endcase
      if (io_early_fault) begin failure<=1; state<=Complete; end
    end
  end
endmodule

module sanm_dense_column_adjust (
  input logic clk,rst_n,geometry_valid,flush,
  input logic [11:0] features,
  input logic [7:0] weight_zero,activation_zero,
  input logic s_valid,
  input logic [3:0] s_column,
  input logic [31:0] s_sum,
  output logic [15:0][31:0] adjustments,
  output logic complete
);
  // Supported SANM projection widths are 512, 560 and 2048. 560=512+32+16.
  // The largest zero-point term is 2048*255, fitting in 19 unsigned bits.
  logic [18:0] base;
  wire [18:0] wz={11'b0,weight_zero};
  always_ff @(posedge clk) if (geometry_valid) begin
    case (features)
      12'd2048: base<=wz<<11;
      12'd560:  base<=(wz<<9)+(wz<<5)+(wz<<4);
      default:  base<=wz<<9;
    endcase
  end

  // The INT32 product wraps as in the original two's-complement expression.
  // Its low 32 bits consist of one 24x8 product and the low eight bits
  // of an 8x8 product. The unsigned split is exact even for negative deltas.
  logic [3:0] valid;
  logic [3:0] sum_col,delta_col,product_col,write_col;
  logic [31:0] sum,delta,write_data;
  (* use_dsp="yes" *) logic [31:0] low_product;
  (* use_dsp="no" *) logic [7:0] high_product;
  always_ff @(posedge clk) begin
    if (s_valid) begin
      sum<=s_sum; sum_col<=s_column;
    end
    if (valid[0]) begin
      delta<={13'b0,base}-sum; delta_col<=sum_col;
    end
    if (valid[1]) begin
      low_product<=delta[23:0]*activation_zero;
      high_product<=delta[31:24]*activation_zero;
      product_col<=delta_col;
    end
    if (valid[2]) begin
      write_data<={8'(low_product[31:24]+high_product),low_product[23:0]};
      write_col<=product_col;
    end
    if (rst_n && !flush && valid[3]) adjustments[write_col]<=write_data;
    if (!rst_n || flush) begin
      valid<=0;
      complete<=0;
    end else begin
      valid<={valid[2:0],s_valid};
      if (valid[3] && write_col==15) complete<=1;
    end
  end
endmodule
