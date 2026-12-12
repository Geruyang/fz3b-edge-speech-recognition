module sanm_ctc_page_load (
    input logic clk, rst_n, ctc_owner, begin_fill, abort_fill,
    input logic [7:0] rows,
    input logic beat_valid, beat_last,
    input logic [127:0] beat_data,
    output logic beat_ready, loaded, fault, store_fire,
    output logic [7:0] num_rows, write_row,
    output logic [8:0] channel,
    output logic [31:0] codes
);
    logic [12:0] missing_beats;
    logic filling, have_word;
    logic [127:0] word;
    logic [1:0] quartet;
    wire consume_word=have_word && quartet==2'd3;
    assign beat_ready = ctc_owner && !abort_fill && filling && missing_beats!=0 &&
                        (!have_word || consume_word);
    assign store_fire = rst_n && ctc_owner && !abort_fill && filling && have_word;
    always_ff @(posedge clk) begin
        if(!rst_n || !ctc_owner || abort_fill) begin
            loaded<=0; fault<=0; filling<=0; have_word<=0; quartet<=0;
        end else if(begin_fill && !filling) begin
            loaded<=0; fault<=rows==0 || rows>192; filling<=rows!=0 && rows<=192;
            num_rows<=rows; missing_beats<={rows,5'd0}; write_row<=0; channel<=0;
            have_word<=0; quartet<=0;
        end else begin
            if(store_fire) begin
                quartet<=quartet+1'b1;
                channel<=channel+9'd4;
                if(channel==508) begin
                    write_row<=write_row+1'b1;
                    if(write_row==num_rows-1'b1) begin filling<=0;loaded<=1;end
                end
                if(consume_word) have_word<=0;
            end
            if(beat_ready && beat_valid) begin
                if(beat_last!=(missing_beats==1)) begin fault<=1; filling<=0; loaded<=0; have_word<=0;end
                else begin missing_beats<=missing_beats-1'b1; word<=beat_data; have_word<=1;end
            end
        end
    end
    assign codes = word[32*quartet+:32];
endmodule
