// Quantized row banks supply one byte per frame and cycle. Contract indexes
// the low and high halves separately so their nonzero channel lists can differ.
module sanm_dense_tile #(
  parameter int ROW_PAIRS=8, RET_ROWS=(ROW_PAIRS==8 ? 4 : 6),
  parameter bit EXCLUSIVE_FILL=1'b0,
  localparam int ROWS=2*ROW_PAIRS, LOW_ROWS=(ROW_PAIRS==8 ? 8 : 10),
  localparam int DEPTH=((192+ROWS-1)/ROWS)*560, AW=$clog2(DEPTH)
) (
  input logic clk,rst_n,flush,
  input logic [11:0] features,
  input logic [7:0] page_rows, input logic store, input logic [7:0] local_row, input logic [10:0] channel, input logic [31:0] codes,
  input logic [7:0] sum_read_row, output logic [18:0] row_sum,
  input logic scan_start, output logic scan_done,
  input logic sparse, input logic [ROWS-1:0] row_mask, input logic [3:0] cache_group,
  input logic start_valid, output logic start_ready, input logic [15:0] tag,
  output logic fetch, input logic fetch_ready, output logic [10:0] fetch_low,fetch_high,
  output logic [10:0] linear_k, output logic linear_pair,
  input logic [127:0] weight_low,weight_high,
  output logic ret_valid, input logic ret_ready, output logic [RET_ROWS*16*27-1:0] totals,
  output logic [RET_ROWS-1:0] ret_mask, output logic [1:0] ret_phase,
  output logic [15:0] ret_tag, output logic ret_last, output logic issue_fire,
  output logic [8:0] issue_mac_slots, output logic local_progress
);
  logic [ROWS*8-1:0] activation;
  logic use_sparse,scan_busy;
  logic [11:0] low_count,high_count,steps,index_count,issued;
  logic [10:0] index_low,index_high;
  logic [1:0] keep1,keep2;
  logic active,idx_valid,issue_valid,issue_ready,out_space,index_space;
  assign index_count=low_count>high_count ? low_count : high_count;
  assign steps=use_sparse ? (index_count==0 ? 12'd4 : index_count) : features;
  assign out_space=!issue_valid || issue_ready;
  assign fetch=out_space && idx_valid && fetch_ready;
  assign index_space=!idx_valid || fetch;
  // Both K values already select the dense ordinal or indexed entry on the
  // accepted index_read edge. They remain paired with idx_valid on a stall.
  // A live first group is never indexed. Capture proof together with K,
  // and hold both on every stall, exactly as the page's index registers do.
  always_ff @(posedge clk) if (active && index_space) begin
    linear_k<=issued[10:0];
    linear_pair<=!use_sparse;
  end
  assign fetch_low=index_low;
  assign fetch_high=index_high;
  sanm_dense_pagecache #(.ROW_PAIRS(ROW_PAIRS),.EXCLUSIVE_FILL(EXCLUSIVE_FILL)) cache(
    .clk,.rst_n,.flush,.features,.page_rows,.store_valid(store),.store_row(local_row),
    .store_channel(channel),.store_codes(codes),.sum_read_row,.row_sum,.scan_start,.scan_busy,.scan_done,
    .cache_group,.sparse,.use_sparse,.low_count,.high_count,.index_read(active && index_space),
    .index_step(issued[10:0]),.index_low,.index_high,.fetch,.fetch_low,.fetch_high,.activation);
  always_ff @(posedge clk) begin
    if (!rst_n || flush) begin active<=0; idx_valid<=0; issue_valid<=0; end
    else if (start_ready && start_valid) begin
      issued<=0; active<=1; idx_valid<=0; issue_valid<=0;
    end else begin
      if (out_space) begin
        issue_valid<=fetch;
        if (fetch) keep2<=keep1;
      end
      if (index_space) idx_valid<=active;
      if (active && index_space) begin
        keep1<={!use_sparse || issued<high_count,!use_sparse || issued<low_count};
        issued<=issued+1'b1;
        if (issued+12'd1==steps) active<=0;
      end
    end
  end
  assign local_progress=scan_busy || store || fetch;
  sanm_matrix #(.ROW_PAIRS(ROW_PAIRS),.RET_ROWS(RET_ROWS)) array_core (
    .clk,.rst(!rst_n),.flush,.cmd_valid(start_valid),.cmd_ready(start_ready),
    .cmd_steps(steps),.cmd_row_mask(row_mask),.cmd_tag(tag),.issue_valid,.issue_ready,
    .issue_activations(activation),.issue_weights_lo(weight_low),.issue_weights_hi(weight_high),
    .issue_keep(keep2),.issue_fire,.issue_mac_slots,.ret_valid,.ret_ready,.ret_data(totals),
    .ret_phase,.ret_row_mask(ret_mask),.ret_tag,.ret_last);
endmodule
