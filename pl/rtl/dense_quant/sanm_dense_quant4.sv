// One scale is shared by a whole projection. Build its exact FP32 division
// decision boundaries once, then quantize a four-sample beat each clock.
module sanm_dense_quant4 (
  input logic clk, rst_n,
  input logic cfg_valid, output logic cfg_ready,
  input logic [31:0] cfg_scale,
  input logic [7:0] cfg_zero,
  output logic cfg_done,
  input logic s_valid, output logic s_ready,
  input logic [127:0] s_samples,
  output logic m_valid, input logic m_ready,
  output logic [31:0] m_codes,
  output logic [9:0] m_sum
);
  logic [31:0] scale_word;
  logic [7:0] zero_point;
  logic building, issuing, special_scale;
  logic [2:0] level;
  logic [6:0] node;
  logic [7:0] node_limit, lower_code;
  logic [8:0] odd_half;

  typedef struct packed {
    logic valid, last, strict;
    logic [2:0] level;
    logic [6:0] node;
    logic [3:0] top_bit;
  } build_slot_t;
  build_slot_t half_slot, midpoint_slot, product_slot;
  logic [8:0] half_word;
  logic [23:0] half_significand;
  logic [24:0] midpoint;
  (* use_dsp = "yes" *) logic [48:0] product;
  logic signed [10:0] boundary_exponent;
  logic [22:0] boundary_fraction;
  logic boundary_tail;
  logic [30:0] threshold_floor, threshold_word;

  logic [9:0] valid;
  logic advance;
  logic [30:0] magnitudes [0:8][0:3];
  logic [7:0] prefixes [0:8][0:3];
  logic negatives [0:8][0:3];
  logic overrides [0:8][0:3];
  logic [7:0] override_codes [0:8][0:3];
  logic [7:0] final_code [0:3];
  logic [8:0] sum01, sum23;
  logic [30:0] root_threshold;
  logic [30:0] boundaries [1:7][0:3];

  function automatic logic [3:0] leading_bit(input logic [8:0] odd);
    logic [3:0] position;
    position = 0;
    for (int i = 1; i < 9; ++i)
      if (odd[i]) position = 4'(i);
    return position;
  endfunction

  // Matches the dense loader's zero bypass followed by sanm_fp_slow FTZ,
  // canonical positive NaN and the existing activation_code saturation.
  function automatic logic [8:0] forced_code(
    input logic [31:0] sample, input logic [31:0] scale, input logic [7:0] zero
  );
    logic [7:0] a_exp, b_exp;
    a_exp = sample[30:23];
    b_exp = scale[30:23];
    if (sample[30:0] == 0) return {1'b1, zero};
    if ((a_exp == 8'hff && sample[22:0] != 0) ||
        (b_exp == 8'hff && scale[22:0] != 0) ||
        (a_exp == 8'hff && b_exp == 8'hff) ||
        (a_exp == 0 && b_exp == 0)) return {1'b1, 8'hff};
    if (a_exp == 8'hff || b_exp == 0)
      return {1'b1, (sample[31] ^ scale[31]) ? 8'h00 : 8'hff};
    if (b_exp == 8'hff || a_exp == 0) return {1'b1, zero};
    return 9'b0;
  endfunction

  function automatic logic [7:0] translate(
    input logic [7:0] magnitude, input logic negative, input logic [7:0] zero
  );
    logic signed [9:0] centered, shifted;
    centered = $signed({2'b0, magnitude});
    shifted = $signed({2'b0, zero}) + (negative ? -centered : centered);
    if (shifted < 0) return 8'h00;
    if (shifted > 10'sd255) return 8'hff;
    return shifted[7:0];
  endfunction

  assign cfg_ready = rst_n && !building && !(|valid);
  assign advance = !valid[9] || m_ready;
  assign s_ready = rst_n && cfg_done && !cfg_valid && advance;
  assign m_valid = rst_n && valid[9];

  assign node_limit = (8'd1 << level) - 8'd1;
  assign lower_code = ({node, 1'b1} << (3'd7 - level)) - 8'd1;
  assign odd_half = {lower_code, 1'b1};
  assign half_significand = 24'(half_word) << (5'd23 - {1'b0, half_slot.top_bit});
  // h=k+1/2 has an even FP32 significand. For even k it rounds to k;
  // the crossing is strictly above midpoint(h,nextfloat(h)). For odd k
  // it rounds to k+1, starting at midpoint(prevfloat(h),h), inclusive.
  assign boundary_exponent = $signed({3'b0, scale_word[30:23]}) +
                             $signed({7'b0, product_slot.top_bit}) -
                             11'sd1 + $signed({10'b0, product[48]});
  assign boundary_fraction = product[48] ? product[47:25] : product[46:24];
  assign boundary_tail = (|product[23:0]) || (product[48] && product[24]);
  assign threshold_floor = {boundary_exponent[7:0], boundary_fraction};
  always_comb begin
    if (boundary_exponent <= 0) threshold_word = 31'h00800000;
    else if (boundary_exponent >= 255) threshold_word = 31'h7f800000;
    else threshold_word = threshold_floor + 31'(product_slot.strict || boundary_tail);
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      cfg_done <= 0;
      building <= 0;
      issuing <= 0;
      special_scale <= 0;
      half_slot.valid <= 0;
      midpoint_slot.valid <= 0;
      product_slot.valid <= 0;
    end else begin
      if (cfg_valid && cfg_ready) begin
        cfg_done <= 0;
        scale_word <= cfg_scale;
        zero_point <= cfg_zero;
        building <= 1;
        special_scale <= cfg_scale[30:23] == 0 || cfg_scale[30:23] == 8'hff;
        issuing <= cfg_scale[30:23] != 0 && cfg_scale[30:23] != 8'hff;
        level <= 0;
        node <= 0;
      end
      if (issuing) begin
        if (node == node_limit[6:0]) begin
          node <= 0;
          if (level == 3'd7) issuing <= 0;
          else level <= level + 1'b1;
        end else node <= node + 1'b1;
      end
      if ((building && special_scale) || (product_slot.valid && product_slot.last)) begin
        building <= 0;
        cfg_done <= 1;
      end
      half_slot.valid <= issuing;
      midpoint_slot.valid <= half_slot.valid;
      product_slot.valid <= midpoint_slot.valid;
      if (issuing) begin
        half_slot.last <= level == 3'd7 && node == 7'd127;
        half_slot.strict <= !lower_code[0];
        half_slot.level <= level;
        half_slot.node <= node;
        half_slot.top_bit <= leading_bit(odd_half);
        half_word <= odd_half;
      end
      if (half_slot.valid) begin
        midpoint_slot <= half_slot;
        midpoint <= half_slot.strict ? {half_significand, 1'b0} + 25'd1 :
                                       {half_significand, 1'b0} - 25'd1;
      end
      if (midpoint_slot.valid) begin
        product_slot <= midpoint_slot;
        product <= {1'b1, scale_word[22:0]} * midpoint;
      end
    end
  end

  always_ff @(posedge clk)
    if (product_slot.valid && product_slot.level == 0) root_threshold <= threshold_word;

  for (genvar stage = 1; stage < 8; ++stage) begin : g_thresholds
    for (genvar pair_index = 0; pair_index < 2; ++pair_index) begin : g_pairs
      sanm_dense_quant_lut_pair #(.ADDR_BITS(stage)) table_pair (
        .clk, .write_valid(product_slot.valid && product_slot.level == 3'(stage)),
        .write_address(product_slot.node[stage-1:0]), .write_word(threshold_word),
        .read_address_a(prefixes[stage][2*pair_index][stage-1:0]),
        .read_address_b(prefixes[stage][2*pair_index+1][stage-1:0]),
        .read_word_a(boundaries[stage][2*pair_index]),
        .read_word_b(boundaries[stage][2*pair_index+1])
      );
    end
  end

  for (genvar lane = 0; lane < 4; ++lane) begin : lanes
    logic [31:0] sample;
    logic [8:0] forced;
    assign sample = s_samples[32*lane+:32];
    assign forced = forced_code(sample, scale_word, zero_point);
    assign final_code[lane] = overrides[8][lane] ? override_codes[8][lane] :
                              translate(prefixes[8][lane], negatives[8][lane], zero_point);

    always_ff @(posedge clk) begin
      if (advance && s_valid && s_ready) begin
        magnitudes[0][lane] <= sample[30:0];
        prefixes[0][lane] <= '0;
        negatives[0][lane] <= sample[31] ^ scale_word[31];
        overrides[0][lane] <= forced[8];
        override_codes[0][lane] <= forced[7:0];
      end
      if (advance && valid[8]) m_codes[8*lane+:8] <= final_code[lane];
    end

    for (genvar stage = 0; stage < 8; ++stage) begin : search
      logic [30:0] boundary;
      logic upper;
      if (stage == 0) begin : root_boundary
        assign boundary = root_threshold;
      end else begin : branch_boundaries
        assign boundary = boundaries[stage][lane];
      end
      assign upper = magnitudes[stage][lane] >= boundary;
      always_ff @(posedge clk) begin
        if (advance && valid[stage]) begin
          magnitudes[stage+1][lane] <= magnitudes[stage][lane];
          prefixes[stage+1][lane] <= {prefixes[stage][lane][6:0], upper};
          negatives[stage+1][lane] <= negatives[stage][lane];
          overrides[stage+1][lane] <= overrides[stage][lane];
          override_codes[stage+1][lane] <= override_codes[stage][lane];
        end
      end
    end
  end

  assign sum01 = {1'b0, final_code[0]} + {1'b0, final_code[1]};
  assign sum23 = {1'b0, final_code[2]} + {1'b0, final_code[3]};
  always_ff @(posedge clk) begin
    if (!rst_n) valid <= '0;
    else if (advance) valid <= {valid[8:0], s_valid && s_ready};
    if (advance && valid[8]) m_sum <= {1'b0, sum01} + {1'b0, sum23};
  end
endmodule

// The single-port read shares the write address. Config writes and queries
// occupy disjoint epochs, so one dual-read copy can serve each pair of lanes.
module sanm_dense_quant_lut_pair #(
  parameter int ADDR_BITS = 1
) (
  input logic clk, write_valid,
  input logic [ADDR_BITS-1:0] write_address, read_address_a, read_address_b,
  input logic [30:0] write_word,
  output logic [30:0] read_word_a, read_word_b
);
  logic [ADDR_BITS-1:0] addr_a;
  assign addr_a = write_valid ? write_address : read_address_a;

  if (ADDR_BITS <= 5) begin : g_32
    logic [4:0] spo, dpo;
    assign spo = 5'(addr_a);
    assign dpo = 5'(read_address_b);
    for (genvar b = 0; b < 31; ++b) begin : g_bits
      RAM32X1D ram (
        .A0(spo[0]), .A1(spo[1]), .A2(spo[2]), .A3(spo[3]), .A4(spo[4]),
        .DPRA0(dpo[0]), .DPRA1(dpo[1]), .DPRA2(dpo[2]), .DPRA3(dpo[3]), .DPRA4(dpo[4]),
        .D(write_word[b]), .WE(write_valid), .WCLK(clk),
        .SPO(read_word_a[b]), .DPO(read_word_b[b])
      );
    end
  end else begin : g_64
    localparam int BANKS = 1 << (ADDR_BITS - 6);
    logic [30:0] read_a [BANKS], read_b [BANKS];
    for (genvar bank = 0; bank < BANKS; ++bank) begin : g_banks
      logic we;
      if (BANKS == 1) begin : g_one
        assign we = write_valid;
      end else begin : g_even_odd
        assign we = write_valid && addr_a[6] == 1'(bank);
      end
      for (genvar b = 0; b < 31; ++b) begin : g_bits
        RAM64X1D ram (
          .A0(addr_a[0]), .A1(addr_a[1]), .A2(addr_a[2]), .A3(addr_a[3]), .A4(addr_a[4]), .A5(addr_a[5]),
          .DPRA0(read_address_b[0]), .DPRA1(read_address_b[1]), .DPRA2(read_address_b[2]),
          .DPRA3(read_address_b[3]), .DPRA4(read_address_b[4]), .DPRA5(read_address_b[5]),
          .D(write_word[b]), .WE(we), .WCLK(clk), .SPO(read_a[bank][b]), .DPO(read_b[bank][b])
        );
      end
    end
    if (BANKS == 1) begin : g_one
      assign read_word_a = read_a[0];
      assign read_word_b = read_b[0];
    end else begin : g_even_odd
      assign read_word_a = read_a[addr_a[6]];
      assign read_word_b = read_b[read_address_b[6]];
    end
  end
endmodule
