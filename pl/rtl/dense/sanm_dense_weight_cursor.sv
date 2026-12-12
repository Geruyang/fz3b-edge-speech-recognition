// Each stored address is a tile start. All SANM tile strides are multiples
// of 256 bytes, so the low byte remains the descriptor's original low byte.
module sanm_dense_weight_cursor (
  input logic clk,rst_n,page_start,take,
  input logic [1:0] stage,input logic [11:0] features,input logic [31:0] base,
  input logic [7:0] compute_ordinal,
  output logic geometry_ok,available,bank,
  output logic [7:0] tag,output logic [31:0] address
);
  logic [31:0] max_base;
  always_comb case (stage)
    0: max_base=features==560 ? 32'h3ff2e000 : 32'h3ff40000;
    1: max_base=32'h3ffc0000;
    default: max_base=32'h3ff00000;
  endcase
  // The end is exclusive. Check the whole projection against the same
  // 1 GiB aperture as the AXI adapter before any tile or row can be issued.
  assign geometry_ok=base[3:0]==0 && base<=max_base;
  logic live;
  logic [7:0] ordinal,last_ordinal,tag_step,low_byte;
  logic [1:0] operand;
  logic [21:0] address_high;
  logic signed [12:0] step,straight;
  assign straight=features==2048 ? 13'sd128 : (features==560 ? 13'sd35 : 13'sd32);
  assign bank=ordinal[0];
  assign address={2'b0,address_high,low_byte};
  assign available=live && (ordinal==compute_ordinal || ordinal==compute_ordinal+8'd1);
  always_ff @(posedge clk) begin
    if (!rst_n) live<=0;
    else if (page_start) begin
      live<=1; ordinal<=0;tag<=0;operand<=0;tag_step<=1;step<=straight;
      address_high<=base[29:8];low_byte<=base[7:0];
      case (stage)
        0: last_ordinal<=95;
        2: last_ordinal<=127;
        default: last_ordinal<=31;
      endcase
    end else if (take) begin
      live<=ordinal!=last_ordinal;
      ordinal<=ordinal+1'b1;
      tag<=tag+tag_step;
      address_high<=address_high+{{9{step[12]}},step};
      // Prepare the step one accepted tile before each Q/K/V transition.
      // Q7->K0 and K7->V0 move +25 physical tiles, V7->next Q0 moves -63.
      if (stage==0 && ordinal[2:0]==6) begin
        if (operand==2) begin
          tag_step<=8'hc1;step<=features==560 ? -13'sd2205 : -13'sd2016;
        end else begin
          tag_step<=25;step<=features==560 ? 13'sd875 : 13'sd800;
        end
      end else begin
        tag_step<=1;step<=straight;
      end
      if (ordinal[2:0]==7) operand<=operand==2 ? 0 : operand+1'b1;
    end
  end
endmodule
