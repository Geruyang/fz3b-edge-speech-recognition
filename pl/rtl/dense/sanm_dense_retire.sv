// VFlow serializes the array's result directly into the 32-row stream.
// GroupOut and Guard insert the four-packet GroupTotals buffer before serialization.
module sanm_dense_retire #(parameter int VARIANT=0, GROUP_ROWS=VARIANT==2 ? 6 : 4) (
  input logic clk,rst_n,flush,
  input logic s_valid,output logic s_ready,input logic [GROUP_ROWS*432-1:0] s_dots,
  input logic [GROUP_ROWS-1:0] s_mask,input logic [1:0] s_phase,input logic [15:0] s_tag,
  output logic m_valid,input logic m_ready, output logic [431:0] m_dots,
  output logic [7:0] m_row,m_tile, output logic advance
);
  localparam int PACKET_BITS=GROUP_ROWS*432+GROUP_ROWS+2+16;
  logic [PACKET_BITS-1:0] group_data;
  logic group_valid,group_take;
  if (VARIANT==0) begin : serial_retirement
    assign group_valid=s_valid;
    assign group_data={s_tag,s_phase,s_mask,s_dots};
    assign s_ready=group_take;
  end else begin : group_retirement
    (* ram_style="distributed" *) logic [PACKET_BITS-1:0] groups[4];
    logic [1:0] head,tail;
    logic [2:0] count;
    assign s_ready=(count!=4) || group_take;
    assign group_valid=count!=0;
    assign group_data=groups[head];
    always_ff @(posedge clk) begin
      if (!rst_n || flush) begin head<=0; tail<=0; count<=0; end
      else begin
        if (s_valid && s_ready) begin groups[tail]<={s_tag,s_phase,s_mask,s_dots}; tail<=tail+1'b1; end
        if (group_take) head<=head+1'b1;
        case ({s_valid && s_ready,group_take})
          2'b10: count<=count+1'b1;
          2'b01: count<=count-1'b1;
          default: ;
        endcase
      end
    end
  end
  logic [GROUP_ROWS*432-1:0] digits;
  logic [GROUP_ROWS-1:0] mask;
  logic [1:0] phase;
  logic [15:0] tag;
  assign {tag,phase,mask,digits}=group_data;
  logic [2:0] lane;
  logic [4:0] head,tail;
  logic [5:0] count;
  (* ram_style="distributed" *) logic [447:0] rows[32];
  logic row_push,row_pop,shift;
  assign m_valid=count!=0;
  assign row_pop=m_valid && m_ready;
  assign shift=group_valid && (!mask[lane] || count!=32 || row_pop);
  assign row_push=shift && mask[lane];
  assign group_take=shift && lane==3'(GROUP_ROWS-1);
  assign {m_row,m_tile,m_dots}=rows[head];
  assign advance=shift || row_pop;
  always_ff @(posedge clk) begin
    if (!rst_n || flush) begin lane<=0; head<=0; tail<=0; count<=0; end
    else begin
      if (shift) lane<=group_take ? 0 : lane+1'b1;
      if (row_push) begin
        rows[tail]<={8'(tag[15:8]+8'(phase)*8'(GROUP_ROWS)+8'(lane)),tag[7:0],digits[432*lane+:432]};
        tail<=tail+1'b1;
      end
      if (row_pop) head<=head+1'b1;
      case ({row_push,row_pop})
        2'b10: count<=count+1'b1;
        2'b01: count<=count-1'b1;
        default: ;
      endcase
    end
  end
endmodule
