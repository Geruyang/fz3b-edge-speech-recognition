// Restore one column per cycle, including the boundary between queued rows.
module sanm_dense_restore_stream (
  input logic clk, rst_n, flush,
  input logic start_valid, output logic start_ready,
  input logic [15:0][26:0] dots,
  input logic [15:0][31:0] correction, bias,
  input logic [18:0] row_sum, input logic [7:0] weight_zero,
  input logic [31:0] product_scale, input logic do_relu,
  input logic [15:0] s_tag,
  output logic valid, input logic ready, output logic [511:0] data,
  output logic [31:0] absolute_max, output logic [15:0] m_tag,
  output logic progress
);
  import sanm_dense_math_pkg::*;

  // Each accepted row reserves its result slot until the writer takes it.
  // The extra wrap bit distinguishes an empty queue from all four slots full.
  logic [2:0] input_ptr, issue_ptr, scale_ptr, bias_ptr, done_ptr, output_ptr;
  logic [3:0] issue_col, scale_col, bias_col, done_col;
  logic live, full, take_input, take_output;
  assign live = rst_n && !flush;
  assign valid = live && done_ptr != output_ptr;
  assign take_output = valid && ready;
  assign full = input_ptr == (output_ptr ^ 3'b100);
  assign start_ready = live && (!full || take_output);
  assign take_input = start_valid && start_ready;

  (* use_dsp = "no" *) logic [26:0] row_product;
  logic [26:0] adjustment[4];
  logic [31:0] scales[4], maxima[4];
  logic relus[4];
  logic [15:0] tags[4];
  logic [31:0] centered, converted, multiplied, restored;
  logic [31:0] magnitudes, row_max, next_max;
  logic [15:0][26:0] selected_dots;
  logic [15:0][31:0] selected_correction, selected_bias;
  logic cast_ready, cast_valid, scale_ready, scale_valid, bias_ready, bias_valid;
  logic issue_valid, issue_fire, scale_fire, bias_fire, done_fire;

  assign row_product = weight_zero * row_sum;
  assign centered = {5'b0, selected_dots[issue_col]} + selected_correction[issue_col]
                    - {5'b0, adjustment[issue_ptr[1:0]]};
  assign issue_valid = live && issue_ptr != input_ptr;
  assign issue_fire = issue_valid && cast_ready;
  assign scale_fire = cast_valid && scale_ready;
  assign bias_fire = scale_valid && bias_ready;
  assign done_fire = bias_valid && live;
  assign m_tag = tags[output_ptr[1:0]];
  assign absolute_max = maxima[output_ptr[1:0]];
  assign magnitudes = {1'b0, restored[30:0]};
  assign next_max = (!relus[done_ptr[1:0]] || !restored[31]) && magnitudes > row_max
                    ? magnitudes : row_max;
  assign progress = take_input || issue_fire || scale_fire || bias_fire || done_fire || take_output;

  for (genvar col = 0; col < 16; col++) begin : g_column
    (* ram_style = "distributed" *) logic [26:0] raw[4];
    (* ram_style = "distributed" *) logic [31:0] corrections[4], biases[4], results[4];
    assign selected_dots[col] = raw[issue_ptr[1:0]];
    assign selected_correction[col] = corrections[issue_ptr[1:0]];
    assign selected_bias[col] = biases[bias_ptr[1:0]];
    assign data[32*col+:32] = results[output_ptr[1:0]];
    always_ff @(posedge clk) begin
      if (take_input) begin
        raw[input_ptr[1:0]] <= dots[col];
        corrections[input_ptr[1:0]] <= correction[col];
        biases[input_ptr[1:0]] <= bias[col];
      end
      if (done_fire && done_col == 4'(col))
        results[done_ptr[1:0]] <= relus[done_ptr[1:0]] ? relu(restored) : restored;
    end
  end

  sanm_fp_lane #(.OP_MASK(10'h040)) cast_lane (
    .clk, .rst_n(live), .s_valid(issue_valid), .s_ready(cast_ready), .s_op(4'd6),
    .s_a(centered), .s_b(32'b0), .m_valid(cast_valid), .m_ready(scale_ready), .m_data(converted));
  sanm_fp_lane #(.OP_MASK(10'h004)) scale_lane (
    .clk, .rst_n(live), .s_valid(cast_valid), .s_ready(scale_ready), .s_op(4'd2), .s_a(converted),
    .s_b(scales[scale_ptr[1:0]]), .m_valid(scale_valid), .m_ready(bias_ready), .m_data(multiplied));
  sanm_fp_lane #(.OP_MASK(10'h001)) bias_lane (
    .clk, .rst_n(live), .s_valid(scale_valid), .s_ready(bias_ready), .s_op(4'd0), .s_a(multiplied),
    .s_b(selected_bias[bias_col]), .m_valid(bias_valid), .m_ready(live), .m_data(restored));

  always_ff @(posedge clk) begin
    if (!live) begin
      input_ptr <= '0;
      issue_ptr <= '0;
      scale_ptr <= '0;
      bias_ptr <= '0;
      done_ptr <= '0;
      output_ptr <= '0;
      issue_col <= '0;
      scale_col <= '0;
      bias_col <= '0;
      done_col <= '0;
      row_max <= '0;
    end else begin
      if (take_input) begin
        input_ptr <= input_ptr + 1'b1;
        adjustment[input_ptr[1:0]] <= row_product;
        scales[input_ptr[1:0]] <= product_scale;
        relus[input_ptr[1:0]] <= do_relu;
        tags[input_ptr[1:0]] <= s_tag;
      end
      if (issue_fire) begin
        issue_col <= issue_col + 1'b1;
        if (&issue_col) issue_ptr <= issue_ptr + 1'b1;
      end
      // Each counter advances only when its own ordered lane accepts a value.
      // This binds scale and bias to the original row across any lane stall.
      if (scale_fire) begin
        scale_col <= scale_col + 1'b1;
        if (&scale_col) scale_ptr <= scale_ptr + 1'b1;
      end
      if (bias_fire) begin
        bias_col <= bias_col + 1'b1;
        if (&bias_col) bias_ptr <= bias_ptr + 1'b1;
      end
      if (done_fire) begin
        done_col <= done_col + 1'b1;
        if (&done_col) begin
          maxima[done_ptr[1:0]] <= next_max;
          done_ptr <= done_ptr + 1'b1;
          row_max <= '0;
        end else row_max <= next_max;
      end
      if (take_output) output_ptr <= output_ptr + 1'b1;
    end
  end
endmodule
