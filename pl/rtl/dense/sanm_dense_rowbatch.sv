// Tile-major raw QKV/expansion writes. One vector carries four successive
// AXI words. The V consumer receives an independent copy of each V vector.
module sanm_dense_rowbatch (
  input logic clk,rst_n,clear,
  input logic forward_v,input logic s_valid,output logic s_ready,input logic [511:0] s_data,
  output logic w_valid,input logic w_ready,output logic [127:0] w_data,
  output logic v_valid,input logic v_ready,output logic [511:0] v_data,
  output logic empty
);
  logic full,words_pending,v_pending;
  logic [1:0] beat;
  logic [511:0] packet;
  logic words_finished,v_finished,released,push;
  assign empty=!full;
  assign w_valid=full && words_pending;
  assign w_data=packet[128*beat+:128];
  assign v_valid=full && v_pending;
  assign v_data=packet;
  assign words_finished=!words_pending || (w_ready && beat==3);
  assign v_finished=!v_pending || v_ready;
  assign released=full && words_finished && v_finished;
  assign s_ready=!full || released;
  assign push=s_valid && s_ready;
  always_ff @(posedge clk) begin
    if (!rst_n || clear) begin full<=0; words_pending<=0; v_pending<=0; beat<=0; end
    else if (push) begin
      packet<=s_data; full<=1; words_pending<=1; v_pending<=forward_v; beat<=0;
    end else begin
      if (w_valid && w_ready) begin
        beat<=beat+1'b1; if (beat==3) words_pending<=0;
      end
      if (v_valid && v_ready) v_pending<=0;
      if (released) full<=0;
    end
  end
endmodule
