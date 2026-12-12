// One independent filtered image. Assemble four sequential column reads into
// the ordered 128-bit DDR beat, retaining the assembled result until accepted.
module sanm_filter_guard_result (
    input logic clk,rst_n,
    input logic wr_en,input logic [7:0] wr_row,input logic [3:0] wr_lane,input logic [31:0] wr_data,
    input logic line_valid,output logic line_ready,input logic [7:0] line_row,input logic [1:0] line_group,
    output logic word_valid,input logic word_ready,output logic [127:0] word_data
);
    logic busy,pending;
    logic [7:0] row;
    logic [1:0] grp,issued,return_slot;
    logic [31:0] q;
    wire start=line_ready && line_valid;
    wire reading=start || busy;
    wire [3:0] column=start ? {line_group,2'b00} : {grp,issued};
    wire [7:0] selected_row=start ? line_row : row;
    function automatic logic [11:0] index_of(input logic [3:0] lane,input logic [7:0] r);
        return r<192 ? ({1'b0,lane,7'b0}+{2'b0,lane,6'b0}+{4'b0,r}) : 12'hfff;
    endfunction
    assign line_ready=rst_n && !wr_en && !busy && !pending && (!word_valid || word_ready);
    sanm_guard_scratch #(.WIDTH(32)) storage (
        .clk,.ce(wr_en || reading),.we(wr_en),
        .address(wr_en ? index_of(wr_lane,wr_row) : index_of(column,selected_row)),
        .data(wr_data),.result(q));
    always_ff @(posedge clk)begin
        if(!rst_n)begin busy<=0;pending<=0;word_valid<=0;issued<=0;return_slot<=0;row<=0;grp<=0;end
        else begin
            if(word_valid && word_ready)word_valid<=0;
            pending<=reading;
            if(reading)return_slot<=column[1:0];
            if(start)begin row<=line_row;grp<=line_group;issued<=1;busy<=1;end
            else if(busy)begin
                if(issued==3)busy<=0;
                else issued<=issued+1'b1;
            end
            if(pending)begin
                word_data[32*return_slot+:32]<=q;
                if(return_slot==3)word_valid<=1;
            end
        end
    end
`ifndef SYNTHESIS
    always_ff @(posedge clk)if(rst_n && wr_en && (busy || pending))
        $fatal(1,"FSMN filtered fill/drain ownership collision");
`endif
endmodule
