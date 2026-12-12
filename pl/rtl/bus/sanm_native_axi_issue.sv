`timescale 1ns/1ps
// Independent AXI address issuer. All bursts are INCR at the port width.
// KEEP the presented VALID and its payload through a stop until READY.
module sanm_native_axi_issue #(
    parameter integer BYTE_SHIFT = 4,
    parameter integer MAX_OUTSTANDING = 4
) (
    input logic clk, rst_n, start, stop,
    input logic [31:0] address,
    input logic [15:0] beats,
    input logic response_end,
    output logic busy, outstanding,
    output logic [31:0] axi_addr,
    output logic [7:0] axi_len,
    output logic axi_valid,
    input logic axi_ready
);
    localparam integer CreditBits = $clog2(MAX_OUTSTANDING + 1);
    localparam integer PageBits = 12 - BYTE_SHIFT;
    localparam integer WordBits = 30 - BYTE_SHIFT;
    logic [CreditBits-1:0] used;
    logic [WordBits-1:0] word_address;
    logic [15:0] remaining;
    logic [PageBits:0] page_beats;
    logic [6:0] chunk;
    logic [6:0] issued_beats;

    always_comb begin
        page_beats = (PageBits+1)'(1 << PageBits) - {1'b0, word_address[PageBits-1:0]};
        chunk = (remaining >= 16'd64) ? 7'd64 : remaining[6:0];
        if (page_beats < (PageBits+1)'(chunk)) chunk = 7'(page_beats);
    end
    assign busy = axi_valid || remaining != 0;
    assign outstanding = used != 0;
    assign issued_beats = axi_len[6:0] + 7'd1;
    assign axi_addr = {2'b00, word_address, {BYTE_SHIFT{1'b0}}};

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            used <= '0;
            axi_valid <= 1'b0;
            remaining <= '0;
        end else begin
            unique case ({axi_valid && axi_ready, response_end})
                2'b10: used <= used + 1'b1;
                2'b01: used <= used - 1'b1;
                default: ;
            endcase
            if (axi_valid && axi_ready) axi_valid <= 1'b0;
            if (start) begin
                word_address <= address[29:BYTE_SHIFT];
                remaining <= beats;
            end else if (axi_valid && axi_ready) begin
                // This address register serves the presented burst and the
                // next burst. It advances only after an AXI handshake.
                word_address <= word_address + WordBits'(issued_beats);
                remaining <= stop ? '0 : remaining - 16'(issued_beats);
            end else if (stop) begin
                remaining <= '0;
            end else if (!axi_valid && remaining != 0 && used < CreditBits'(MAX_OUTSTANDING)) begin
                axi_valid <= 1'b1;
                axi_len <= {1'b0, chunk} - 8'd1;
            end
        end
    end
endmodule
