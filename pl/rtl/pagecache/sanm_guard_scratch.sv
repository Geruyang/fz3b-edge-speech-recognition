// Shared guarded mixed-width memory. Each 11-bit stripe occupies one RAMB36E2.
// The submodule is the original handwritten RAMB36E2 mapping in optimized/.
module sanm_guard_scratch #(parameter int WIDTH=32) (
  input  logic clk, ce, we,
  input  logic [11:0] address,
  input  logic [WIDTH-1:0] data,
  output logic [WIDTH-1:0] result
);
  wire legal = address < 12'd3072;
  deep_scratch_ram #(.WIDTH(WIDTH)) storage (
    .clk, .ce, .we(we && legal),
    .address(legal ? address : 12'd0), .data, .result
  );
endmodule
