`timescale 1ns/1ps
// One independent logical read and write command. Address and data channels
// are independent. A logical command may span many 64-beat bursts and pages.
module sanm_native_axi_port #(
    parameter integer DATA_BITS = 128,
    parameter bit READ_ONLY = 1'b0
) (
    input logic clk, rst_n,
    input logic rd_cmd_valid,
    output logic rd_cmd_ready,
    input logic [31:0] rd_addr,
    input logic [15:0] rd_beats,
    output logic rd_valid,
    input logic rd_ready,
    output logic [DATA_BITS-1:0] rd_data,
    output logic rd_last, rd_error,
    output logic rd_done_valid,
    input logic rd_done_ready,
    output logic rd_done_error,
    input logic wr_cmd_valid,
    output logic wr_cmd_ready,
    input logic [31:0] wr_addr,
    input logic [15:0] wr_beats,
    input logic wr_valid,
    output logic wr_ready,
    input logic [DATA_BITS-1:0] wr_data,
    input logic [(DATA_BITS/8)-1:0] wr_strb,
    input logic wr_last,
    output logic wr_done_valid,
    input logic wr_done_ready,
    output logic wr_done_error,
    output logic arvalid,
    input logic arready,
    output logic [31:0] araddr,
    output logic [7:0] arlen,
    input logic rvalid,
    output logic rready,
    input logic [DATA_BITS-1:0] rdata,
    input logic rlast,
    input logic [1:0] rresp,
    output logic awvalid,
    input logic awready,
    output logic [31:0] awaddr,
    output logic [7:0] awlen,
    output logic wvalid,
    input logic wready,
    output logic [DATA_BITS-1:0] wdata,
    output logic [(DATA_BITS/8)-1:0] wstrb,
    output logic wlast,
    input logic bvalid,
    output logic bready,
    input logic [1:0] bresp
);
    localparam integer ByteShift = $clog2(DATA_BITS/8);
    localparam integer PageBits = 12 - ByteShift;
    function automatic logic in_range(input logic [31:0] addr, input logic [15:0] count);
        logic last_bank;
        logic [16:0] bank_end;
        begin
            // A command has at most 65,535 words. Only the final bank of
            // 65,536 native words can cross the top of the 1 GiB aperture.
            last_bank = &addr[29:ByteShift+16];
            bank_end = {1'b0,addr[ByteShift+:16]} + {1'b0,count};
            return count != 0 && addr[ByteShift-1:0] == '0 &&
                   addr[31:30] == '0 && (!last_bank || bank_end <= 17'h10000);
        end
    endfunction

    logic reading, r_fault, r_poison;
    logic r_issue_busy, r_pending;
    logic [15:0] r_left;
    logic [PageBits-1:0] r_page;
    logic [5:0] r_pos;
    wire r_first = rd_cmd_valid && rd_cmd_ready;
    wire r_start = r_first && in_range(rd_addr, rd_beats);
    wire r_transfer = rvalid && rready;
    wire r_boundary = r_left == 16'd1 || (&r_page) || (&r_pos);
    wire bad_rlast = rlast != r_boundary;
    assign rd_cmd_ready = rst_n && !reading && !rd_done_valid && !r_poison;
    assign rready = rst_n && reading && r_pending && (r_poison || !rd_valid || rd_ready);

    sanm_native_axi_issue #(.BYTE_SHIFT(ByteShift)) read_issue (
        .clk, .rst_n, .start(r_start), .stop(r_poison),
        .address(rd_addr), .beats(rd_beats), .response_end(r_transfer && rlast),
        .busy(r_issue_busy), .outstanding(r_pending),
        .axi_addr(araddr), .axi_len(arlen), .axi_valid(arvalid), .axi_ready(arready)
    );

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            reading <= 1'b0;
            r_fault <= 1'b0;
            r_poison <= 1'b0;
            rd_valid <= 1'b0;
            rd_done_valid <= 1'b0;
            rd_done_error <= 1'b0;
        end else begin
            if (rd_done_valid && rd_done_ready) rd_done_valid <= 1'b0;
            if (rd_valid && rd_ready) rd_valid <= 1'b0;
            if (r_first) begin
                if (r_start) begin
                    reading <= 1'b1;
                    r_fault <= 1'b0;
                    r_left <= rd_beats;
                    r_page <= rd_addr[11:ByteShift];
                    r_pos <= '0;
                end else begin
                    rd_done_error <= 1'b1;
                    rd_done_valid <= 1'b1;
                end
            end
            if (r_transfer && !r_poison) begin
                rd_data <= rdata;
                rd_last <= r_left == 16'd1;
                rd_error <= (|rresp) || bad_rlast;
                rd_valid <= 1'b1;
                r_left <= r_left - 1'b1;
                r_page <= r_page + 1'b1;
                r_pos <= r_boundary ? '0 : r_pos + 1'b1;
                if ((|rresp) || bad_rlast) r_fault <= 1'b1;
                if (bad_rlast) r_poison <= 1'b1;
            end
            // A malformed burst permanently isolates this direction. A fault
            // receipt is possible only after RLAST for every published AR.
            if (reading && (r_left == 0 || r_poison) &&
                !r_issue_busy && !r_pending && !rd_valid) begin
                reading <= 1'b0;
                rd_done_valid <= 1'b1;
                rd_done_error <= r_fault;
            end
        end
    end

    if (READ_ONLY) begin : g_read_only
        assign wr_cmd_ready = rst_n && !wr_done_valid;
        assign wr_ready = 1'b0;
        assign wr_done_error = 1'b1;
        assign {awvalid, awaddr, awlen, wvalid, wdata, wstrb, wlast, bready} = '0;
        always_ff @(posedge clk) begin
            if (!rst_n) wr_done_valid <= 1'b0;
            else if (wr_cmd_valid && wr_cmd_ready) wr_done_valid <= 1'b1;
            else if (wr_done_valid && wr_done_ready) wr_done_valid <= 1'b0;
        end
    end else begin : g_write
        logic writing, w_fault;
        logic w_issue_busy, w_pending;
        logic [15:0] w_left;
        logic [PageBits-1:0] w_page;
        logic [5:0] w_pos;
        // One 65,535-beat command can contain at most 1,025 physical bursts.
        logic [10:0] data_bursts;
        wire w_first = wr_cmd_valid && wr_cmd_ready;
        wire w_start = w_first && in_range(wr_addr, wr_beats);
        wire w_end = wvalid && wready && wlast;
        wire b_end = bvalid && bready;
        wire w_boundary = w_left == 16'd1 || (&w_page) || (&w_pos);
        assign wr_cmd_ready = rst_n && !writing && !wr_done_valid;
        assign wr_ready = writing && w_left != 0 && (!wvalid || wready);
        assign bready = rst_n && writing && w_pending && data_bursts != 0;
        sanm_native_axi_issue #(.BYTE_SHIFT(ByteShift)) write_issue (
            .clk, .rst_n, .start(w_start), .stop(1'b0),
            .address(wr_addr), .beats(wr_beats), .response_end(b_end),
            .busy(w_issue_busy), .outstanding(w_pending),
            .axi_addr(awaddr), .axi_len(awlen), .axi_valid(awvalid), .axi_ready(awready)
        );
        always_ff @(posedge clk) begin
            if (!rst_n) begin
                writing <= 1'b0;
                w_fault <= 1'b0;
                wvalid <= 1'b0;
                wr_done_valid <= 1'b0;
                wr_done_error <= 1'b0;
                data_bursts <= '0;
            end else begin
                if (wr_done_valid && wr_done_ready) wr_done_valid <= 1'b0;
                if (wvalid && wready) wvalid <= 1'b0;
                if (w_first) begin
                    if (w_start) begin
                        writing <= 1'b1;
                        w_fault <= 1'b0;
                        w_left <= wr_beats;
                        w_page <= wr_addr[11:ByteShift];
                        w_pos <= '0;
                    end else begin
                        wr_done_valid <= 1'b1;
                        wr_done_error <= 1'b1;
                    end
                end
                if (wr_valid && wr_ready) begin
                    wvalid <= 1'b1;
                    wdata <= wr_data;
                    wstrb <= wr_strb;
                    wlast <= w_boundary;
                    w_left <= w_left - 1'b1;
                    w_page <= w_page + 1'b1;
                    w_pos <= w_boundary ? '0 : w_pos + 1'b1;
                    if (wr_last != (w_left == 16'd1)) w_fault <= 1'b1;
                end
                unique case ({w_end,b_end})
                    2'b10: data_bursts <= data_bursts + 1'b1;
                    2'b01: data_bursts <= data_bursts - 1'b1;
                    default: ;
                endcase
                if (b_end && |bresp) w_fault <= 1'b1;
                if (writing && w_left == 0 && !wvalid &&
                    !w_issue_busy && !w_pending && data_bursts == 0) begin
                    writing <= 1'b0;
                    wr_done_valid <= 1'b1;
                    wr_done_error <= w_fault;
                end
            end
        end
    end
endmodule
