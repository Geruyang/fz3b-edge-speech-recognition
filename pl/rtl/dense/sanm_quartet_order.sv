// Retain the existing registered data word. The only payload metadata
// crossing registers is the partial presence reduction and three selectors.
module sanm_quartet_order (
  input logic clk, capture, prepare,
  input logic [511:0] packet, held_word,
  input logic [1:0] beat,
  output logic [3:0] mask,
  output logic [2:0] count,
  output logic [127:0] literal
);
  logic [3:0][3:0] parts;
  for (genvar q=0; q<4; q++) begin : quartet
    for (genvar w=0; w<4; w++) begin : word_presence
      always_ff @(posedge clk)
        if (capture) parts[q][w] <= |packet[q*128+w*32+:32];
    end
    assign mask[q] = |parts[q];
  end

  logic [5:0] next_order, order;
  always_comb begin
    case (mask)
      4'h0: begin next_order=6'h00; count=3'd0; end
      4'h1: begin next_order=6'h00; count=3'd1; end
      4'h2: begin next_order=6'h01; count=3'd1; end
      4'h3: begin next_order=6'h04; count=3'd2; end
      4'h4: begin next_order=6'h02; count=3'd1; end
      4'h5: begin next_order=6'h08; count=3'd2; end
      4'h6: begin next_order=6'h09; count=3'd2; end
      4'h7: begin next_order=6'h24; count=3'd3; end
      4'h8: begin next_order=6'h03; count=3'd1; end
      4'h9: begin next_order=6'h0c; count=3'd2; end
      4'ha: begin next_order=6'h0d; count=3'd2; end
      4'hb: begin next_order=6'h34; count=3'd3; end
      4'hc: begin next_order=6'h0e; count=3'd2; end
      4'hd: begin next_order=6'h38; count=3'd3; end
      4'he: begin next_order=6'h39; count=3'd3; end
      4'hf: begin next_order=6'h24; count=3'd4; end
      default: begin next_order='0; count='0; end
    endcase
  end
  always_ff @(posedge clk)
    if (prepare) order <= next_order;
  logic [1:0] source;
  always_comb begin
    case (beat)
      0: source=order[1:0];
      1: source=order[3:2];
      2: source=order[5:4];
      default: source=2'd3;
    endcase
    case (source)
      0: literal=held_word[127:0];
      1: literal=held_word[255:128];
      2: literal=held_word[383:256];
      default: literal=held_word[511:384];
    endcase
  end
endmodule
