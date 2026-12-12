// Functional integration harness with the actual release FP32 restore datapath.
module ctc_retire_test_top_restore_client (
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
    input logic clk, rst, abort_job, submit, commit, winner_ready, raw_valid,
    input logic [7:0] rows,
    input logic [14:0] classes,
    input logic [7:0] raw_row,
    input logic [10:0] raw_tile,
    input logic [15:0][26:0] dots,
    input logic [15:0][31:0] correction, bias,
    input logic [18:0] row_sum,
    input logic [7:0] weight_zero,
    input logic [31:0] scale,
    output logic idle, fault, commit_ready, winner_valid, raw_ready,
    output logic [7:0] winner_row,
    output logic [14:0] winner_class,
    output logic [31:0] winner_bits,
    output logic score_valid, score_ready,
    output logic [511:0] scores,
    output logic [7:0] score_row,
    output logic [10:0] score_tile,
    output logic audit_valid,
    output logic [7:0] audit_row,
    output logic [14:0] audit_class,
    output logic [31:0] audit_bits
);
    logic [1:0] tag_ptr;
    logic [18:0] tags[4];
    logic [15:0] tag;
    always_ff @(posedge clk) begin
        if (rst || abort_job) tag_ptr <= 0;
        else if (raw_valid && raw_ready) begin
            tags[tag_ptr] <= {raw_tile,raw_row};
            tag_ptr <= tag_ptr + 1'b1;
        end
    end
    assign {score_tile,score_row} = tags[tag[1:0]];
      assign ctc_flush = abort_job;
  assign ctc_s_valid = raw_valid;
  assign raw_ready = ctc_s_ready;
  assign ctc_dots = dots;
  assign ctc_correction = correction;
  assign ctc_bias = bias;
  assign ctc_row_sum = row_sum;
  assign ctc_weight_zero = weight_zero;
  assign ctc_product_scale = scale;
  assign ctc_s_tag = tag_ptr;
  assign score_valid = ctc_m_valid;
  assign ctc_m_ready = score_ready;
  assign scores = ctc_m_data;
  assign tag[1:0] = ctc_m_tag;
    vflow_ctc_retire retire (
        .clk,.rst,.abort_job,.submit,.rows,.classes,.idle,.fault,.commit_ready,.commit,
        .s_valid(score_valid),.s_ready(score_ready),.s_row(score_row),.s_tile(score_tile),
        .s_scores(scores),.winner_valid,.winner_ready,.winner_row,.winner_class,.winner_bits,
        .audit_valid,.audit_row,.audit_class,.audit_bits
    );
endmodule
