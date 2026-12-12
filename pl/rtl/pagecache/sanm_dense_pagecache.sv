// One quantized activation page shared by all output weight tiles.
// A short projection occupies one page of up to 192 rows. For a 2048-input
// contraction the same physical storage holds 6 issue groups (96 or 108 rows).
module sanm_dense_pagecache #(parameter int ROW_PAIRS=8, parameter bit EXCLUSIVE_FILL=1'b0,
  localparam int LANES=2*ROW_PAIRS, LOW_LANES=(ROW_PAIRS==9 ? 10 : 8)
) (
  input logic clk,rst_n,flush,
  input logic [11:0] features,
  input logic [7:0] page_rows,
  input logic store_valid,
  input logic [7:0] store_row,
  input logic [10:0] store_channel,
  input logic [31:0] store_codes,
  input logic [7:0] sum_read_row,
  output logic [18:0] row_sum,
  input logic scan_start,
  output logic scan_busy,scan_done,
  input logic [3:0] cache_group,
  input logic sparse,
  output logic use_sparse,
  output logic [11:0] low_count,high_count,
  input logic index_read,
  input logic [10:0] index_step,
  output logic [10:0] index_low,index_high,
  input logic fetch,
  input logic [10:0] fetch_low,fetch_high,
  output logic [LANES*8-1:0] activation
);
  localparam int TABLES=5, CAP=1536;
  localparam int IDX_BITS=$clog2(TABLES*CAP);

  // Quantizer visits each row in consecutive groups of four channels.
  wire [8:0] sum01={1'b0,store_codes[7:0]}+{1'b0,store_codes[15:8]};
  wire [8:0] sum23={1'b0,store_codes[23:16]}+{1'b0,store_codes[31:24]};
  wire [9:0] quartet_sum={1'b0,sum01}+{1'b0,sum23};
  logic [18:0] running_sum;
  wire [18:0] sum_next=(store_channel==0 ? 19'd0 : running_sum)+19'(quartet_sum);
  (* ram_style="distributed" *) logic [18:0] sums[0:191];
  assign row_sum=sums[sum_read_row];
  always_ff @(posedge clk)
    if (store_valid && rst_n && !flush) begin
      running_sum<=sum_next;
      if (12'(store_channel)+12'd4==features) sums[store_row]<=sum_next;
    end

  // Group zero consumes the arriving weight stream densely. The remaining
  // five issue groups each retain two independent 1536-entry K lists.
  typedef logic [IDX_BITS-1:0] idx_addr_t;
  function automatic idx_addr_t table_base(input logic [3:0] group_id);
    case (group_id)
      4'd2: return idx_addr_t'(1536);
      4'd3: return idx_addr_t'(3072);
      4'd4: return idx_addr_t'(4608);
      4'd5: return idx_addr_t'(6144);
      default: return '0;
    endcase
  endfunction
  (* ram_style="block" *) logic [10:0] low_indices[0:TABLES*CAP-1];
  (* ram_style="block" *) logic [10:0] high_indices[0:TABLES*CAP-1];
  logic [11:0] low_lengths[1:TABLES],high_lengths[1:TABLES];
  logic [TABLES:1] group_present;
  logic [3:0] scan_group;
  logic [7:0] group_row;
  logic [LANES-1:0] scan_mask;
  logic [11:0] next_k;
  wire scan_fetch=scan_busy && next_k<12'd2048;
  wire [3:0] active_group=scan_busy ? scan_group : cache_group;
  wire [10:0] active_low=scan_busy ? next_k[10:0] : fetch_low;
  wire [10:0] active_high=scan_busy ? next_k[10:0] : fetch_high;
  sanm_dense_page_ram #(.ROW_PAIRS(ROW_PAIRS),.EXCLUSIVE_FILL(EXCLUSIVE_FILL)) page (
    .clk,.features,.store_valid(store_valid && rst_n && !flush),
    .store_row,.store_channel,.store_codes,.fetch(scan_busy ? scan_fetch : fetch),
    .read_group(active_group),.read_low(active_low),.read_high(active_high),.activation
  );

  function automatic logic [LANES-1:0] valid_rows(
    input logic [7:0] first_row, input logic [7:0] rows
  );
    for (int r=0;r<LANES;r++)
      valid_rows[r]=(9'(first_row)+9'(r))<9'(rows);
  endfunction
  logic [LANES-1:0] nonzero;
  for (genvar r=0;r<LANES;r++) begin : mask_absent
    assign nonzero[r]=scan_mask[r] && (|activation[8*r+:8]);
  end
  logic ram_valid,present_valid,low_present,high_present;
  logic [10:0] ram_k,present_k;
  logic [11:0] n_low,n_high;
  logic [IDX_BITS-1:0] scan_base;
  wire [11:0] next_low=n_low+12'(low_present);
  wire [11:0] next_high=n_high+12'(high_present);
  wire scan_retire=scan_busy && present_valid && rst_n && !flush;
  wire [7:0] next_group_row=group_row+8'(LANES);
  always_ff @(posedge clk) begin
    if (scan_retire && low_present && n_low<12'(CAP))
      low_indices[scan_base+idx_addr_t'(n_low)]<=present_k;
    if (scan_retire && high_present && n_high<12'(CAP))
      high_indices[scan_base+idx_addr_t'(n_high)]<=present_k;
  end
  always_ff @(posedge clk) begin
    if (!rst_n || flush) begin
      scan_busy<=0; scan_done<=0; ram_valid<=0; present_valid<=0; group_present<='0;
    end else begin
      scan_done<=0;
      if (store_valid) group_present<='0;
      if (scan_start && !scan_busy) begin
        group_present<='0; scan_group<=1; scan_base<=0; group_row<=8'(LANES);
        scan_mask<=valid_rows(8'(LANES),page_rows);
        next_k<=0; ram_valid<=0; present_valid<=0; n_low<=0; n_high<=0;
        if (features==2048 && page_rows>8'(LANES) && page_rows<=8'(LANES*6))
          scan_busy<=1;
        else scan_done<=1;
      end else if (scan_busy) begin
        ram_valid<=scan_fetch;
        if (scan_fetch) begin ram_k<=next_k[10:0]; next_k<=next_k+1'b1; end
        present_valid<=ram_valid;
        if (ram_valid) begin
          present_k<=ram_k;
          low_present<=|nonzero[LOW_LANES-1:0];
          high_present<=|nonzero[LANES-1:LOW_LANES];
        end
        if (present_valid) begin
          n_low<=next_low; n_high<=next_high;
          if (present_k==11'd2047) begin
            low_lengths[scan_group]<=next_low; high_lengths[scan_group]<=next_high;
            group_present[scan_group]<=1;
            if (next_group_row>=page_rows) begin scan_busy<=0; scan_done<=1; end
            else begin
              scan_group<=scan_group+1'b1; scan_base<=scan_base+idx_addr_t'(CAP);
              group_row<=next_group_row; scan_mask<=valid_rows(next_group_row,page_rows);
              next_k<=0; n_low<=0; n_high<=0;
            end
          end
        end
      end
    end
  end
  logic [11:0] selected_low,selected_high;
  always_comb begin
    use_sparse=0; selected_low=features; selected_high=features;
    for (int g=1;g<=TABLES;g++) begin
      if (cache_group==4'(g) && sparse && !scan_busy && group_present[g] &&
          low_lengths[g]<=12'(CAP) && high_lengths[g]<=12'(CAP)) begin
        use_sparse=1; selected_low=low_lengths[g]; selected_high=high_lengths[g];
      end
    end
  end
  assign low_count=selected_low;
  assign high_count=selected_high;
  // The frozen split-index path falls back to k on an exhausted half. That
  // half's MAC keep bit is zero; no uninitialized list slot is exposed.
  wire [IDX_BITS-1:0] read_base=table_base(cache_group);
  wire [IDX_BITS-1:0] read_addr=read_base+idx_addr_t'(index_step);
  logic [10:0] table_low,table_high,dense_step;
  logic indexed_low,indexed_high;
  always_ff @(posedge clk) begin
    if (index_read) begin
      dense_step<=index_step;
      indexed_low<=use_sparse && 12'(index_step)<selected_low;
      indexed_high<=use_sparse && 12'(index_step)<selected_high;
      if (use_sparse && 12'(index_step)<selected_low) table_low<=low_indices[read_addr];
      if (use_sparse && 12'(index_step)<selected_high) table_high<=high_indices[read_addr];
    end
  end
  assign index_low=indexed_low ? table_low : dense_step;
  assign index_high=indexed_high ? table_high : dense_step;
endmodule
