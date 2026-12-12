// Each DDR beat supplies all 16 output-column weights for one input channel.
// A bank is published only after its whole tile has been received successfully.
module sanm_dense_weight_cache #(parameter bit SPLIT_INDEX=1'b0) (
  input logic clk, rst_n,
  input logic fill_valid,
  output logic fill_ready,
  input logic fill_bank,
  input logic [31:0] fill_byte_base,
  input logic [11:0] fill_inputs,
  output logic rd_cmd_valid,
  input logic rd_cmd_ready,
  output logic [31:0] rd_cmd_addr,
  output logic [7:0] rd_cmd_len_m1,
  input logic rd_data_valid,
  output logic rd_data_ready,
  input logic [127:0] rd_data,
  input logic rd_data_last, rd_data_error,
  input logic rd_done_valid, rd_done_error,
  output logic rd_done_ready,
  output logic completion_valid,
  input logic completion_ready,
  output logic completion_error,
  output logic [1:0] bank_loaded,
  input logic fetch_valid, fetch_bank, first_group, output logic fetch_ready,
  // fetch_* are the live stream request. For a split caller only, the
  // actual RAM addresses may come from the independent, retired K lists.
  input logic [10:0] fetch_low, fetch_high,
  input logic [10:0] indexed_low, indexed_high, input logic linear_pair,
  output logic [127:0] weights_low, weights_high
);
  typedef enum logic [2:0] {Idle, Validate, Command, Receive, Response, Complete} state_t;
  state_t state;
  logic bank;
  logic [31:0] address;
  logic [11:0] goal, received;
  logic [8:0] burst_left, burst_size, page_room;
  logic [11:0] remaining;
  logic bad;
  logic [1:0][127:0] a_word,b_word;
  logic read_bank,common_read,forwarded;
  logic [127:0] forwarded_word;
  wire write_beat=rst_n && rd_data_valid && rd_data_ready;
  wire filling_current=bank==fetch_bank && state inside {Command,Receive,Response,Complete};
  wire [11:0] request_index={1'b0,fetch_low};
  wire equal_indices=(fetch_low==fetch_high) && (!SPLIT_INDEX || linear_pair);
  wire [10:0] ram_low=SPLIT_INDEX ? indexed_low : fetch_low;
  wire [10:0] ram_high=SPLIT_INDEX ? indexed_high : fetch_high;
  wire first_live=first_group && filling_current && !bank_loaded[fetch_bank] && !bad;
  wire bypass=first_live && equal_indices && request_index==received && write_beat && !rd_data_error;
  assign fetch_ready=bank_loaded[fetch_bank] ||
                     (first_live && equal_indices && (request_index<received || bypass));
  assign weights_low=forwarded ? forwarded_word : (common_read ? b_word[read_bank] : a_word[read_bank]);
  assign weights_high=forwarded ? forwarded_word : b_word[read_bank];
  for (genvar g=0;g<2;g++) begin : banks
    wire storing=write_beat && bank==1'(g);
    wire reading=fetch_valid && fetch_bank==1'(g) && !bypass;
    // An in-progress dense group only needs one physical read address.
    // Indexed replay starts after the entire tile has retired without error.
    sanm_weight_ram memory(.clk,.a_enable(storing || (reading && !first_group)),
      .a_write(storing),.a_address(storing ? received[10:0] : ram_low),.a_data(rd_data),.a_result(a_word[g]),
      .b_enable(reading),.b_address(ram_high),.b_result(b_word[g]));
  end
  always_ff @(posedge clk) if (fetch_valid) begin
    read_bank<=fetch_bank; common_read<=first_group; forwarded<=bypass;
    if (bypass) forwarded_word<=rd_data;
  end
  // The largest permitted tile is 32 KiB. Only the last 32 KiB window can
  // wrap a 32-bit byte address. Accept an exclusive end of exactly 2^32.
  wire [12:0] end_word={2'b0,address[14:4]}+{1'b0,goal};
  wire invalid_range=address[3:0]!=0 || goal==0 || goal>2048 ||
                     ((&address[31:15]) && end_word>13'd2048);
  assign fill_ready = state == Idle;
  assign completion_valid = state == Complete;
  assign completion_error = bad;
  assign rd_cmd_valid = state == Command;
  assign rd_cmd_addr = address;
  assign rd_data_ready = state == Receive;
  assign rd_done_ready = state == Response || (state==Receive && rd_done_valid && rd_done_error);
  assign remaining = goal - received;
  assign page_room = 9'd256 - {1'b0, address[11:4]};
  always_comb begin
    burst_size = (remaining > 12'd64) ? 9'd64 : remaining[8:0];
    if (page_room < burst_size) burst_size = page_room;
  end
  assign rd_cmd_len_m1 = 8'(burst_size - 9'd1);
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state <= Idle;
      bank_loaded <= '0;
      bad <= 1'b0;
    end else case (state)
      Idle: if (fill_valid) begin
        bank <= fill_bank;
        bank_loaded[fill_bank] <= 1'b0;
        address <= fill_byte_base;
        goal <= fill_inputs;
        received <= '0;
        bad <= 0;
        state <= Validate;
      end
      Validate: begin
        bad <= invalid_range;
        state <= invalid_range ? Complete : Command;
      end
      Command: if (rd_cmd_ready) begin
        burst_left <= burst_size;
        state <= Receive;
      end
      Receive: if (rd_done_valid && rd_done_error) begin bad<=1; state<=Complete; end
      else if (rd_data_valid) begin
        address <= address + 32'd16;
        received <= received + 12'd1;
        burst_left <= burst_left - 9'd1;
        bad <= bad || rd_data_error || (rd_data_last != (burst_left == 1));
        if (rd_data_last) state <= Response;
      end
      Response: if (rd_done_valid) begin
        bad <= bad || rd_done_error;
        if (bad || rd_done_error) state <= Complete;
        else if (received == goal) begin
          bank_loaded[bank] <= 1'b1;
          state <= Complete;
        end else state <= Command;
      end
      Complete: if (completion_ready) state <= Idle;
      default: state <= Idle;
    endcase
  end
endmodule
