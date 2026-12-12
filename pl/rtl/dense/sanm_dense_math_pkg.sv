package sanm_dense_math_pkg;
  // FP quotient x/scale is already rounded to binary32 by the shared FP unit.
  function automatic logic [7:0] activation_code(input logic [31:0] quotient,
                                                   input logic [7:0] zero_point);
    logic [7:0] exponent;
    logic [23:0] mantissa;
    logic [24:0] half_unit, whole, remainder;
    logic [8:0] magnitude;
    logic signed [10:0] translated;
    int unsigned shift;
    exponent = quotient[30:23];
    mantissa = {1'b1, quotient[22:0]};
    magnitude = '0;
    if (exponent >= 8'd135) begin
      magnitude = 9'd256;
    end else if (exponent >= 8'd126) begin
      shift = 150 - int'(unsigned'(exponent));
      whole = {1'b0, mantissa} >> shift;
      half_unit = 25'd1 << (shift - 1);
      remainder = {1'b0, mantissa} & ((half_unit << 1) - 25'd1);
      magnitude = whole[8:0] + 9'(remainder > half_unit ||
                                   (remainder == half_unit && whole[0]));
    end
    translated = $signed({3'b0, zero_point}) +
                 (quotient[31] ? -$signed({2'b0,magnitude}) : $signed({2'b0,magnitude}));
    if (translated < 0) return 8'd0;
    if (translated > 255) return 8'd255;
    return translated[7:0];
  endfunction

  function automatic logic [31:0] relu(input logic [31:0] value);
    // IEEE comparison value < 0 keeps the negative-zero payload intact.
    return (value[31] && |value[30:0]) ? 32'b0 : value;
  endfunction

  function automatic logic [11:0] input_features(input logic [1:0] stage,
                                                   input logic [9:0] initial_width);
    case (stage)
      2'd0: return {2'b0,initial_width};
      2'd3: return 12'd2048;
      default: return 12'd512;
    endcase
  endfunction

  function automatic logic [11:0] output_features(input logic [1:0] stage);
    case (stage)
      2'd0: return 12'd1536;
      2'd2: return 12'd2048;
      default: return 12'd512;
    endcase
  endfunction
endpackage
