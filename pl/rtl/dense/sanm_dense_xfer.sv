// One logical transfer. Read and write completion is separate from the last beat.
module sanm_dense_xfer (
  input logic clk, rst_n,
  input logic cmd_valid, cmd_write,
  output logic cmd_ready,
  input logic [2:0] cmd_port,
  input logic [31:0] cmd_addr,
  input logic [15:0] cmd_beats,
  output logic data_valid, input logic data_ready, output logic [127:0] data_read,
  input logic put_valid, output logic put_ready, input logic [127:0] data_write,
  output logic done_valid, input logic done_ready, output logic done_error, output logic early_fault,
  `include "actor_mem_ports.svh"
);
  typedef enum logic [1:0] {Idle, Send, Data, Finish} state_t;
  state_t state;
  logic write_op, sticky_error;
  logic [2:0] port_id;
  logic [31:0] address;
  logic [15:0] count, left;
  assign cmd_ready = state == Idle;
  assign early_fault = state==Data && (write_op ? wr_done_valid[port_id] && wr_done_error[port_id] :
                                                   rd_done_valid[port_id] && rd_done_error[port_id]);
  always_comb begin
    rd_cmd_valid='0; rd_addr='0; rd_beats='0; rd_ready='0; rd_done_ready='0;
    wr_cmd_valid='0; wr_addr='0; wr_beats='0; wr_valid='0; wr_data='0; wr_strb='0;
    wr_last='0; wr_done_ready='0; data_valid=1'b0; put_ready=1'b0;
    data_read=rd_data[port_id]; done_valid=1'b0; done_error=1'b0;
    if (state==Send && write_op) begin
      wr_cmd_valid[port_id]=1'b1; wr_addr[port_id]=address; wr_beats[port_id]=count;
    end else if (state==Send) begin
      rd_cmd_valid[port_id]=1'b1; rd_addr[port_id]=address; rd_beats[port_id]=count;
    end
    if (state==Data && write_op) begin
      wr_valid[port_id]=put_valid; wr_data[port_id]=data_write;
      wr_strb[port_id]=(port_id==2 || port_id==3) ? 16'h000f : 16'hffff;
      wr_last[port_id]=left==1; put_ready=wr_ready[port_id];
    end else if (state==Data) begin
      rd_ready[port_id]=data_ready; data_valid=rd_valid[port_id];
    end
    if (state==Finish) begin
      done_valid=write_op ? wr_done_valid[port_id] : rd_done_valid[port_id];
      done_error=sticky_error || (write_op ? wr_done_error[port_id] : rd_done_error[port_id]);
      if (write_op) wr_done_ready[port_id]=done_ready;
      else rd_done_ready[port_id]=done_ready;
    end
    if (early_fault) begin
      if (write_op) wr_done_ready[port_id]=1'b1;
      else rd_done_ready[port_id]=1'b1;
    end
  end
  always_ff @(posedge clk) begin
    if (!rst_n) begin state<=Idle; port_id<='0; end
    else case (state)
      Idle: if (cmd_valid) begin
        port_id<=cmd_port; write_op<=cmd_write; address<=cmd_addr;
        count<=cmd_beats; left<=cmd_beats; sticky_error<=1'b0; state<=Send;
      end
      Send: if (write_op ? wr_cmd_ready[port_id] : rd_cmd_ready[port_id]) state<=Data;
      Data: if (early_fault) state<=Idle;
      else if (write_op ? (put_ready && put_valid) : (data_ready && data_valid)) begin
        left<=left-1'b1;
        if (!write_op) sticky_error<=sticky_error || rd_error[port_id] || (rd_last[port_id]!=(left==1));
        if (write_op ? left==1 : rd_last[port_id]) state<=Finish;
      end
      Finish: if (done_valid && done_ready) state<=Idle;
      default: state<=Idle;
    endcase
  end
endmodule
