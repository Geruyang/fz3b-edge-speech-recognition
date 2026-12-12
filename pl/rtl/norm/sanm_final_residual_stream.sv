// Add contraction and residual on the output store stream; no extra memory traversal.
module sanm_final_residual_stream (
    input logic clk,rst_n,
    input logic s_valid,output logic s_ready,
    input logic [31:0] s_residual,s_projection,
    input logic s_first,s_last,input logic [16:0] s_index,
    output logic m_valid,input logic m_ready,
    output logic [31:0] m_data,output logic m_first,m_last,
    output logic range_valid,input logic range_ready,
    output logic [31:0] range_lo,range_hi
);
    logic [18:0] markers[16];
    logic [3:0] wr,rd;
    logic [4:0] count;
    logic closing,add_ready,add_valid,admit,push,pop;
    logic [16:0] index,zero_index;
    logic zero_seen;
    wire is_zero=m_data[30:0]=='0;
    wire newest_zero=is_zero && (!zero_seen || index>=zero_index);
    function automatic logic [31:0] key(input logic [31:0] value);
        if (value[30:0]=='0) return 32'h80000000;
        return value[31] ? ~value : value^32'h80000000;
    endfunction
    assign admit=!closing && count<16;
    assign s_ready=add_ready && admit;
    assign push=s_valid && s_ready;
    assign m_valid=add_valid && count!=0;
    assign pop=m_valid && m_ready;
    assign {m_first,m_last,index}=markers[rd];
    sanm_fp_lane #(.OP_MASK(10'b1)) adder(
        .clk,.rst_n,.s_valid(s_valid && admit),.s_ready(add_ready),.s_op(4'd0),
        .s_a(s_residual),.s_b(s_projection),.m_valid(add_valid),.m_ready(m_ready && count!=0),.m_data
    );
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            wr<=0; rd<=0; count<=0; closing<=0; range_valid<=0; range_lo<=0; range_hi<=0;
            zero_seen<=0; zero_index<=0;
        end else begin
            if (push) begin
                markers[wr]<={s_first,s_last,s_index};
                wr<=wr+1'b1;
                if (s_last) closing<=1;
            end
            if (pop) begin
                rd<=rd+1'b1;
                // Tile-major arrival order can reverse two logical row-major zero indices.
                if (m_first || key(m_data)<key(range_lo) || (newest_zero && range_lo[30:0]=='0))
                    range_lo<=m_data;
                if (m_first || key(m_data)>key(range_hi) || (newest_zero && range_hi[30:0]=='0))
                    range_hi<=m_data;
                if (m_first || newest_zero) begin zero_seen<=is_zero; zero_index<=index; end
                if (m_last) range_valid<=1;
            end
            case ({push,pop})
                2'b10: count<=count+1'b1;
                2'b01: count<=count-1'b1;
                default: ;
            endcase
            if (range_valid && range_ready) begin range_valid<=0; closing<=0; end
        end
    end
endmodule
