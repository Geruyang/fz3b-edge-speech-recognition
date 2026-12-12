// One native 2048x128 bank: A writes or reads, B independently reads.
module sanm_weight_ram (
    input logic clk,
    input logic a_enable, a_write,
    input logic [10:0] a_address,
    input logic [127:0] a_data,
    output logic [127:0] a_result,
    input logic b_enable,
    input logic [10:0] b_address,
    output logic [127:0] b_result
);
    logic b_read;

    // The caller can bypass the incoming word when it needs that word on a
    // write cycle. Do not send an overlapping A-write/B-read to the primitive.
    assign b_read = b_enable && !(a_enable && a_write && a_address == b_address);

`ifdef VERILATOR
    logic [127:0] contents[2048];
    initial foreach (contents[i]) contents[i] = '0;
    initial begin
        a_result = '0;
        b_result = '0;
    end
    always @(posedge clk) begin
        if (a_enable) begin
            if (a_write) contents[a_address] <= a_data;
            else a_result <= contents[a_address];
        end
        if (b_read) b_result <= contents[b_address];
    end
`else
    // An 18-bit word uses sixteen data bits and two native parity bits.
    for (genvar lane = 0; lane < 7; lane++) begin : g_wide
        logic [31:0] a_value, b_value;
        logic [3:0] a_parity, b_parity;
        assign a_result[lane*18+:18] = {a_parity[1:0], a_value[15:0]};
        assign b_result[lane*18+:18] = {b_parity[1:0], b_value[15:0]};

        RAMB36E2 #(
            .CLOCK_DOMAINS("COMMON"), .DOA_REG(0), .DOB_REG(0),
            .READ_WIDTH_A(18), .WRITE_WIDTH_A(18),
            .READ_WIDTH_B(18), .WRITE_WIDTH_B(0),
            .WRITE_MODE_A("NO_CHANGE"), .WRITE_MODE_B("NO_CHANGE")
        ) mem (
            .CLKARDCLK(clk), .CLKBWRCLK(clk),
            .ENARDEN(a_enable), .ENBWREN(b_read),
            .ADDRARDADDR({a_address,4'b0}), .ADDRBWRADDR({b_address,4'b0}),
            .WEA({2'b0,{2{a_write}}}), .WEBWE(8'b0),
            .DINADIN({16'b0,a_data[lane*18+:16]}), .DINPADINP({2'b0,a_data[lane*18+16+:2]}),
            .DINBDIN(32'b0), .DINPBDINP(4'b0),
            .DOUTADOUT(a_value), .DOUTPADOUTP(a_parity),
            .DOUTBDOUT(b_value), .DOUTPBDOUTP(b_parity),
            .ADDRENA(1'b1), .ADDRENB(1'b1), .REGCEAREGCE(1'b0), .REGCEB(1'b0),
            .RSTRAMARSTRAM(1'b0), .RSTRAMB(1'b0), .RSTREGARSTREG(1'b0), .RSTREGB(1'b0),
            .CASDIMUXA(1'b0), .CASDIMUXB(1'b0), .CASDINA(32'b0), .CASDINB(32'b0),
            .CASDINPA(4'b0), .CASDINPB(4'b0), .CASDOMUXA(1'b0), .CASDOMUXB(1'b0),
            .CASDOMUXEN_A(1'b0), .CASDOMUXEN_B(1'b0),
            .CASINDBITERR(1'b0), .CASINSBITERR(1'b0), .CASOREGIMUXA(1'b0), .CASOREGIMUXB(1'b0),
            .CASOREGIMUXEN_A(1'b0), .CASOREGIMUXEN_B(1'b0),
            .ECCPIPECE(1'b0), .INJECTDBITERR(1'b0), .INJECTSBITERR(1'b0), .SLEEP(1'b0)
        );
    end

    logic [15:0] a_tail, b_tail;
    assign a_result[127:126] = a_tail[1:0];
    assign b_result[127:126] = b_tail[1:0];
    RAMB18E2 #(
        .CLOCK_DOMAINS("COMMON"), .DOA_REG(0), .DOB_REG(0),
        .READ_WIDTH_A(9), .WRITE_WIDTH_A(9),
        .READ_WIDTH_B(9), .WRITE_WIDTH_B(0),
        .WRITE_MODE_A("NO_CHANGE"), .WRITE_MODE_B("NO_CHANGE")
    ) tail (
        .CLKARDCLK(clk), .CLKBWRCLK(clk), .ENARDEN(a_enable), .ENBWREN(b_read),
        .ADDRARDADDR({a_address,3'b0}), .ADDRBWRADDR({b_address,3'b0}),
        .WEA({1'b0,a_write}), .WEBWE(4'b0),
        .DINADIN({14'b0,a_data[127:126]}), .DINPADINP(2'b0),
        .DINBDIN(16'b0), .DINPBDINP(2'b0),
        .DOUTADOUT(a_tail), .DOUTPADOUTP(), .DOUTBDOUT(b_tail), .DOUTPBDOUTP(),
        .ADDRENA(1'b1), .ADDRENB(1'b1), .REGCEAREGCE(1'b0), .REGCEB(1'b0),
        .RSTRAMARSTRAM(1'b0), .RSTRAMB(1'b0), .RSTREGARSTREG(1'b0), .RSTREGB(1'b0),
        .CASDIMUXA(1'b0), .CASDIMUXB(1'b0), .CASDINA(16'b0), .CASDINB(16'b0),
        .CASDINPA(2'b0), .CASDINPB(2'b0), .CASDOMUXA(1'b0), .CASDOMUXB(1'b0),
        .CASDOMUXEN_A(1'b0), .CASDOMUXEN_B(1'b0),
        .CASOREGIMUXA(1'b0), .CASOREGIMUXB(1'b0),
        .CASOREGIMUXEN_A(1'b0), .CASOREGIMUXEN_B(1'b0), .SLEEP(1'b0)
    );
`endif
endmodule
