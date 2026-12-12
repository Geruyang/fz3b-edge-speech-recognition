`timescale 1ns/1ps

// Observe AXI handshakes on the frozen HLS master's side of the fabric.
// A write is retired by its B handshake, and a read by its final R beat.
module fz_sanm_dma_watch (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk CLK",
       X_INTERFACE_PARAMETER = "XIL_INTERFACENAME clk, ASSOCIATED_RESET rst_n, FREQ_HZ 200000000" *)
    input wire clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 rst_n RST",
       X_INTERFACE_PARAMETER = "XIL_INTERFACENAME rst_n, POLARITY ACTIVE_LOW" *)
    input wire rst_n,
    input wire awvalid, awready, wvalid,
    input wire bvalid, bready,
    input wire [1:0] bresp,
    input wire arvalid, arready,
    input wire rvalid, rready, rlast,
    input wire [1:0] rresp,
    output wire idle,
    output logic error_seen,
    output logic ownership_unknown
);
    // Generated HLS ports request at most 16 outstanding transactions.
    logic [5:0] pending_reads, pending_writes;
    wire read_begin = arvalid && arready;
    wire read_end = rvalid && rready && rlast;
    wire write_begin = awvalid && awready;
    wire write_end = bvalid && bready;
    assign idle = pending_reads == 0 && pending_writes == 0 &&
                  !arvalid && !rvalid && !awvalid && !wvalid && !bvalid;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            pending_reads <= 0;
            pending_writes <= 0;
            error_seen <= 0;
            ownership_unknown <= 0;
        end else begin
            case ({read_begin, read_end})
                2'b10: if (&pending_reads) ownership_unknown <= 1;
                       else pending_reads <= pending_reads + 1'b1;
                2'b01: if (pending_reads == 0) ownership_unknown <= 1;
                       else pending_reads <= pending_reads - 1'b1;
                default: ;
            endcase
            case ({write_begin, write_end})
                2'b10: if (&pending_writes) ownership_unknown <= 1;
                       else pending_writes <= pending_writes + 1'b1;
                2'b01: if (pending_writes == 0) ownership_unknown <= 1;
                       else pending_writes <= pending_writes - 1'b1;
                default: ;
            endcase
            if ((write_end && |bresp) || (rvalid && rready && |rresp)) error_seen <= 1;
        end
    end
endmodule
