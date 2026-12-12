// The SANM activation and metadata arrays have 3072 legal addresses.
// A stores nine bits per address in the first three quarters of a RAMB36.
// B stores two bits per address in the last quarter, at two-bit address
// 12288 + address. The two ports always touch different physical cells.
module deep_scratch_ram #(parameter WIDTH=64)(
    input clk, input ce, input we, input [11:0] address,
    input [WIDTH-1:0] data, output [WIDTH-1:0] result
);
    localparam BANKS=(WIDTH+10)/11;
    wire [11*BANKS-1:0] padded={{(11*BANKS-WIDTH){1'b0}},data};
    wire [11*BANKS-1:0] collected;
    assign result=collected[WIDTH-1:0];
    genvar stripe;
    generate for (stripe=0;stripe<BANKS;stripe=stripe+1) begin: banks
        wire [31:0] lower,upper;
        wire [3:0] parity_a;
        assign collected[stripe*11+:11]={upper[1:0],parity_a[0],lower[7:0]};
`ifdef VERILATOR
        // Model the two native address units explicitly for the portable
        // whole-network simulator. XSim checks this mapping against RAMB36E2.
        reg [7:0] bytes[0:4095];
        reg parity[0:4095];
        reg [8:0] qa;
        reg [1:0] qb;
        wire [11:0] byte_b={2'b11,address[11:2]};
        wire [2:0] bit_b={address[1:0],1'b0};
        always @(posedge clk) if (ce) begin
            qa<={parity[address],bytes[address]};
            qb<=bytes[byte_b][bit_b+:2];
            if (we) begin
                bytes[address]<=padded[11*stripe+:8];
                parity[address]<=padded[11*stripe+8];
                bytes[byte_b][bit_b+:2]<=padded[11*stripe+9+:2];
            end
        end
        assign lower={24'b0,qa[7:0]};
        assign parity_a={3'b0,qa[8]};
        assign upper={30'b0,qb};
`else
        RAMB36E2 #(.CLOCK_DOMAINS("COMMON"),.DOA_REG(0),.DOB_REG(0),
                   .READ_WIDTH_A(9),.WRITE_WIDTH_A(9),.READ_WIDTH_B(2),.WRITE_WIDTH_B(2),
                   .WRITE_MODE_A("READ_FIRST"),.WRITE_MODE_B("READ_FIRST")) storage (
            .CLKARDCLK(clk),.CLKBWRCLK(clk),.ENARDEN(ce),.ENBWREN(ce),
            .ADDRARDADDR({address,3'b0}),.ADDRBWRADDR({2'b11,address,1'b0}),
            .WEA({3'b0,we}),.WEBWE({7'b0,we}),
            .DINADIN({24'b0,padded[11*stripe+:8]}),.DINPADINP({3'b0,padded[11*stripe+8]}),
            .DINBDIN({30'b0,padded[11*stripe+9+:2]}),.DINPBDINP(4'b0),
            .DOUTADOUT(lower),.DOUTPADOUTP(parity_a),.DOUTBDOUT(upper),
            .ADDRENA(1'b1),.ADDRENB(1'b1),.REGCEAREGCE(1'b0),.REGCEB(1'b0),
            .RSTRAMARSTRAM(1'b0),.RSTRAMB(1'b0),.RSTREGARSTREG(1'b0),.RSTREGB(1'b0),
            .CASDIMUXA(1'b0),.CASDIMUXB(1'b0),.CASDINA(32'b0),.CASDINB(32'b0),
            .CASDINPA(4'b0),.CASDINPB(4'b0),.CASDOMUXA(1'b0),.CASDOMUXB(1'b0),
            .CASDOMUXEN_A(1'b0),.CASDOMUXEN_B(1'b0),.CASINDBITERR(1'b0),.CASINSBITERR(1'b0),
            .CASOREGIMUXA(1'b0),.CASOREGIMUXB(1'b0),.CASOREGIMUXEN_A(1'b0),.CASOREGIMUXEN_B(1'b0),
            .ECCPIPECE(1'b0),.INJECTDBITERR(1'b0),.INJECTSBITERR(1'b0),.SLEEP(1'b0));
`endif
    end endgenerate
endmodule
