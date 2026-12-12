// Two independent 3072 x 32 signal images. Each accepted row is written in
// physical column-major order, one scalar each cycle. The other image reads
// independently. The tile controller publishes a filled bank only when drained.
module sanm_filter_guard_samples (
    input logic clk,rst_n,
    input logic row_valid, output logic row_ready,
    input logic row_bank, input logic [7:0] row_index, input logic row_padding,
    input logic [511:0] row_data, output logic drained,
    input logic rd_en,rd_bank, input logic [7:0] rd_row,input logic [3:0] rd_lane,
    output logic [31:0] rd_data
);
    logic pending,bank,rd_selected;
    logic [7:0] position;
    logic [3:0] column;
    logic [31:0] slots[16];
    logic [31:0] q[2];

    function automatic logic [11:0] index_of(input logic [3:0] lane,input logic [7:0] row);
        return row<192 ? ({1'b0,lane,7'b0}+{2'b0,lane,6'b0}+{4'b0,row}) : 12'hfff;
    endfunction
    assign row_ready=rst_n && (!pending || column==15);
    assign drained=!pending;
    assign rd_data=q[rd_selected];
    for(genvar i=0;i<2;i++)begin: g_signal
        logic write_cell,read_cell;
        assign write_cell=pending && bank==1'(i);
        assign read_cell=rd_en && rd_bank==1'(i);
        sanm_guard_scratch #(.WIDTH(32)) storage (
            .clk,.ce(write_cell || read_cell),.we(write_cell),
            .address(write_cell ? index_of(column,position) : index_of(rd_lane,rd_row)),
            .data(slots[column]),.result(q[i]));
    end
    always_ff @(posedge clk) begin
        if(!rst_n)begin pending<=0;column<='0;bank<=0;position<='0;rd_selected<=0;end
        else begin
            if(rd_en)rd_selected<=rd_bank;
            if(pending)begin
                if(column==15)pending<=0;
                else column<=column+1'b1;
            end
            if(row_valid && row_ready)begin
                bank<=row_bank;position<=row_index;column<=0;pending<=1;
                for(int i=0;i<16;i++)slots[i]<=row_padding ? 32'b0 : row_data[32*i+:32];
            end
        end
    end
`ifndef SYNTHESIS
    always_ff @(posedge clk)if(rst_n && rd_en && pending && rd_bank==bank)
        $fatal(1,"FSMN fill/read ownership collision");
`endif
endmodule
