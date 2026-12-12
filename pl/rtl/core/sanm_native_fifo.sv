// Registered first word and synchronous RAM tail. In the full state the head
// is already outside the RAM, so simultaneous pop and append use two distinct
// RAM locations. Reset touches control only.
module sanm_native_fifo #(
    parameter int WIDTH = 32,
    parameter int DEPTH = 4,
    parameter STORAGE = "distributed",
    parameter bit HEAD_CREDIT = 0
) (
    input logic clk,rst_n,
    input logic s_valid, output logic s_ready, input logic [WIDTH-1:0] s_data,
    output logic m_valid, input logic m_ready, output logic [WIDTH-1:0] m_data
);
    localparam int PTR = $clog2(DEPTH);
    localparam int COUNT = $clog2(DEPTH+1+int'(HEAD_CREDIT));
    (* ram_style=STORAGE *) logic [WIDTH-1:0] words[0:DEPTH-1];
    logic [PTR-1:0] wr_ptr,rd_ptr;
    logic [COUNT-1:0] count;
    logic [WIDTH-1:0] ram_q,direct_q;
    logic from_ram;
    assign m_valid = count != 0;

    // With local credit, count includes the output register. At count==DEPTH
    // the RAM still has one free address. At DEPTH+1 all addresses are in
    // use: a pop reads the oldest word, and we never write that address on
    // the same edge. The extra slot compensates the one-cycle ready return.
    if (HEAD_CREDIT) begin : local_credit
        assign s_ready = count != COUNT'(DEPTH+1);
    end else begin : fallthrough_credit
        assign s_ready = count < COUNT'(DEPTH) || m_ready;
    end
    wire pop = m_valid && m_ready;
    wire push = s_valid && s_ready;
    wire forward = push && (count == 0 || (count == 1 && pop));
    wire read_ram = pop && count > 1;
    assign m_data = from_ram ? ram_q : direct_q;
    function automatic logic [PTR-1:0] next(input logic [PTR-1:0] ptr);
        return ptr == PTR'(DEPTH-1) ? '0 : ptr + 1'b1;
    endfunction
    always_ff @(posedge clk) begin
        if (push && !forward) words[wr_ptr] <= s_data;
        if (read_ram) ram_q <= words[rd_ptr];
        if (forward) direct_q <= s_data;
    end
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            wr_ptr <= '0;
            rd_ptr <= '0;
            count <= '0;
            from_ram <= 1'b0;
        end else begin
            if (push && !forward) wr_ptr <= next(wr_ptr);
            if (read_ram) rd_ptr <= next(rd_ptr);
            if (read_ram || forward) from_ram <= read_ram;
            if (push && !pop) count <= count + 1'b1;
            if (pop && !push) count <= count - 1'b1;
        end
    end
endmodule
