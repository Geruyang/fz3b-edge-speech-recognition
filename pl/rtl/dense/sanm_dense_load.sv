// Read FP32 quartets and stream four uint8 activation codes into the page banks.
// Both metadata and per-row literal storage have an 8192 byte row pitch.
module sanm_dense_load (
  input logic clk,rst_n,start,compressed,quant_cfg_valid,
  output logic quant_cfg_ready,quant_cfg_done,
  input logic [7:0] first_row,row_count, input logic [11:0] features,
  input logic [31:0] src_base,mask_base,payload_base,scale,input logic [7:0] zero_point,
  output logic cmd_valid,input logic cmd_ready,output logic use_mask,
  output logic [31:0] cmd_addr,output logic [15:0] cmd_beats,
  input logic read_valid,output logic read_ready,input logic [127:0] read_data,
  input logic end_valid,output logic end_ready,input logic end_error,
  output logic code_valid,output logic [7:0] local_row,
  output logic [10:0] channel,output logic [31:0] codes,output logic finished,failed
);
  typedef enum logic [3:0] {Idle,MaskCmd,MaskData,MaskDone,PayloadCmd,Feed,Drain,PayloadDone,NextRow,End} state_t;
  state_t state;
  logic [31:0] masks[0:15];
  logic [4:0] mask_idx;
  logic [9:0] literal_count,mask_population,sent,received,literals_read;
  logic [31:0] src_row_addr;
  logic absent,qvalid,qready,ovalid,oready;
  logic [7:0] abs_row;
  logic [9:0] unused_sum;
  assign abs_row=first_row+local_row;
  assign use_mask=state inside {MaskCmd,MaskData,MaskDone};
  assign cmd_valid=state==MaskCmd || state==PayloadCmd;
  assign cmd_addr=use_mask ? mask_base+(32'(abs_row)<<13) :
                  (compressed ? payload_base+(32'(abs_row)<<13) : src_row_addr);
  assign cmd_beats=use_mask ? 16'd17 : (compressed ? 16'(literal_count) : 16'(features>>2));
  assign absent=compressed && !masks[sent[8:5]][sent[4:0]];
  assign qvalid=state==Feed && (absent || read_valid);
  assign oready=state==Feed || state==Drain;
  assign read_ready=state==MaskData || (state==Feed && !absent && qready);
  assign end_ready=state==MaskDone || state==PayloadDone;
  assign code_valid=ovalid && oready;
  assign channel={received[8:0],2'b00};
  assign finished=state==End;
  sanm_dense_quant4 encoder(.clk,.rst_n,.cfg_valid(quant_cfg_valid),.cfg_ready(quant_cfg_ready),
    .cfg_done(quant_cfg_done),.cfg_scale(scale),.cfg_zero(zero_point),.s_valid(qvalid),.s_ready(qready),
    .s_samples(absent ? 128'b0 : read_data),.m_valid(ovalid),.m_ready(oready),.m_codes(codes),.m_sum(unused_sum));
  always_ff @(posedge clk) begin
    if (!rst_n) begin state<=Idle; failed<=0; end
    else begin
      if (code_valid) received<=received+1'b1;
      case (state)
        Idle: if (start) begin
          local_row<=0; failed<=0; mask_idx<=0; mask_population<=0;
          src_row_addr<=src_base+(32'(first_row)*32'(features)<<2);
          state<=compressed ? MaskCmd : PayloadCmd;
        end
        MaskCmd: if (cmd_ready) state<=MaskData;
        MaskData: if (read_valid) begin
          if (mask_idx<16) begin
            masks[mask_idx[3:0]]<=read_data[31:0];
            mask_population<=mask_population+10'($countones(read_data[31:0]));
          end else begin
            literal_count<=read_data[9:0];
            failed<=read_data[31:0]!=32'(mask_population);
          end
          mask_idx<=mask_idx+1'b1;
          if (mask_idx==16) state<=MaskDone;
        end
        MaskDone: if (end_valid) begin
          if (failed || end_error) begin failed<=1; state<=End; end
          else if (literal_count==0) begin sent<=0; received<=0; literals_read<=0; state<=Feed; end
          else state<=PayloadCmd;
        end
        PayloadCmd: if (cmd_ready) begin sent<=0; received<=0; literals_read<=0; state<=Feed; end
        Feed: if (qvalid && qready) begin
          sent<=sent+1'b1;
          if (!absent) literals_read<=literals_read+1'b1;
          if (sent+10'd1==features[11:2]) state<=Drain;
        end
        Drain: if (received==features[11:2] || (code_valid && received+10'd1==features[11:2]))
          state<=(compressed && literal_count==0) ? NextRow : PayloadDone;
        PayloadDone: if (end_valid) begin
          if (end_error || (compressed && literals_read!=literal_count)) begin failed<=1; state<=End; end
          else state<=NextRow;
        end
        NextRow: if (local_row+8'd1==row_count) state<=End;
          else begin local_row<=local_row+1'b1; mask_idx<=0; mask_population<=0;
            src_row_addr<=src_row_addr+(32'(features)<<2); state<=compressed ? MaskCmd : PayloadCmd; end
        End: state<=Idle;
        default: state<=Idle;
      endcase
    end
  end
endmodule
