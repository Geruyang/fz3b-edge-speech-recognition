// Single-owner head store: loading and execution use opposite ping-pong banks.
module sanm_attention_ram #(parameter bit PACKED_GUARD=0) (
    input logic clk, en, we, input logic [9:0] address,
    input logic [255:0] din, output logic [255:0] dout
);
    if(PACKED_GUARD) begin : compact_store
        // Port A uses 36-bit rows 0..767. Port B uses 9-bit rows 3072..3839.
        // Both read pre-write contents at the same rising edge in disjoint cells.
        logic [9:0] row;
        logic write_valid;
        logic [269:0] data, output_bits;
        assign row = address < 10'd768 ? address : 10'd0;
        assign write_valid = we && address < 10'd768;
        assign data = {14'b0, din};
        for (genvar stripe=0; stripe<6; stripe++) begin : column
            logic [31:0] a_in, a_out, b_out;
            logic [3:0] a_parity_in, a_parity_out, b_parity_out;
            logic [8:0] b_in;
            for (genvar lane=0; lane<4; lane++) begin : byte_lane
                assign a_in[8*lane+:8] = data[36*stripe+9*lane+:8];
                assign a_parity_in[lane] = data[36*stripe+9*lane+8];
                assign output_bits[36*stripe+9*lane+:9] = {a_parity_out[lane], a_out[8*lane+:8]};
            end
            assign b_in = data[216+9*stripe+:9];
            assign output_bits[216+9*stripe+:9] = {b_parity_out[0], b_out[7:0]};
`ifdef VERILATOR
            // Portable model of the primitive's 4096 physical nine-bit cells.
            logic [8:0] cell_data [0:4095];
            always_ff @(posedge clk) if (en) begin
                for (int lane=0; lane<4; lane++) begin
                    {a_parity_out[lane], a_out[8*lane+:8]} <= cell_data[{row,2'(lane)}];
                    if (write_valid)
                        cell_data[{row,2'(lane)}] <= {a_parity_in[lane], a_in[8*lane+:8]};
                end
                {b_parity_out, b_out} <= {3'b0, cell_data[{2'b11,row}][8], 24'b0, cell_data[{2'b11,row}][7:0]};
                if (write_valid)
                    cell_data[{2'b11,row}] <= b_in;
            end
`else
            RAMB36E2 #(
                .CLOCK_DOMAINS("COMMON"), .DOA_REG(0), .DOB_REG(0),
                .READ_WIDTH_A(36), .WRITE_WIDTH_A(36), .READ_WIDTH_B(9), .WRITE_WIDTH_B(9),
                .WRITE_MODE_A("READ_FIRST"), .WRITE_MODE_B("READ_FIRST")
            ) storage (
                .CLKARDCLK(clk), .CLKBWRCLK(clk), .ENARDEN(en), .ENBWREN(en),
                .ADDRARDADDR({row,5'b0}), .ADDRBWRADDR({2'b11,row,3'b0}),
                .ADDRENA(1'b1), .ADDRENB(1'b1), .WEA({4{write_valid}}), .WEBWE({7'b0,write_valid}),
                .DINADIN(a_in), .DINPADINP(a_parity_in), .DINBDIN({24'b0,b_in[7:0]}),
                .DINPBDINP({3'b0,b_in[8]}), .DOUTADOUT(a_out), .DOUTPADOUTP(a_parity_out),
                .DOUTBDOUT(b_out), .DOUTPBDOUTP(b_parity_out),
                .REGCEAREGCE(1'b0), .REGCEB(1'b0), .RSTRAMARSTRAM(1'b0), .RSTRAMB(1'b0),
                .RSTREGARSTREG(1'b0), .RSTREGB(1'b0), .SLEEP(1'b0),
                .CASDIMUXA(1'b0), .CASDIMUXB(1'b0), .CASDINA(32'b0), .CASDINB(32'b0),
                .CASDINPA(4'b0), .CASDINPB(4'b0), .CASDOMUXA(1'b0), .CASDOMUXB(1'b0),
                .CASDOMUXEN_A(1'b0), .CASDOMUXEN_B(1'b0), .CASINDBITERR(1'b0), .CASINSBITERR(1'b0),
                .CASOREGIMUXA(1'b0), .CASOREGIMUXB(1'b0), .CASOREGIMUXEN_A(1'b0), .CASOREGIMUXEN_B(1'b0),
                .ECCPIPECE(1'b0), .INJECTDBITERR(1'b0), .INJECTSBITERR(1'b0)
            );
`endif
        end
        assign dout=output_bits[255:0];
    end else begin: ordinary_store
        (* ram_style="block" *) logic [255:0] mem[0:767];
        wire [9:0] i=address<768 ? address : 10'd0;
        always_ff @(posedge clk)if(en)begin
            if(we && address<768)mem[i]<=din;
            dout<=mem[i];
        end
    end
endmodule
