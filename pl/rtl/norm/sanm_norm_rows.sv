// One shared scalar port plus a local, continuously drained FP32 multiplier.
// Rounding and the order of every 16-chain reduction are unchanged.
// s_x is the original layer input, or the saved Norm2 residual for FINAL.
module sanm_norm_rows (
    input logic clk, rst_n,
    input logic cmd_valid, output logic cmd_ready,
    input logic [1:0] cmd_mode, input logic [9:0] cmd_input_width,
    input logic [7:0] cmd_rows, input logic [31:0] cmd_eps,
    output logic cmd_error,
    input logic s_valid, output logic s_ready,
    input logic [31:0] s_x,s_projected,s_filtered,s_gamma,s_beta,
    output logic m_valid, input logic m_ready,
    output logic [31:0] m_data,m_residual, output logic m_residual_valid,
    output logic [7:0] m_row, output logic [9:0] m_column,
    output logic range_valid, input logic range_ready,
    output logic [31:0] range_lo,range_hi,
    output logic fp_valid, input logic fp_ready,
    output logic [3:0] fp_op, output logic [31:0] fp_a,fp_b,
    input logic fp_result_valid, output logic fp_result_ready,
    input logic [31:0] fp_result
);
    typedef enum logic [4:0] {IDLE, WAIT_ROW, MIX, SKIP, MEAN_SUM, REDUCE_MEAN, MEAN,
        DELTA, SQUARE, VAR_SUM, REDUCE_VAR, VAR_AVG, EPSILON, SQRT, INVERSE,
        UNIT, GAIN, BIAS, FINAL_ADD, EMIT, RANGE, DRAIN_BIAS} state_t;
    localparam logic [1:0] NORM1=0,NORM2=1,FINAL=2;
    localparam logic [3:0] ADD=0,SUB=1,MUL=2,DIV=3,ROOT=4;
    state_t state;
    logic [1:0] mode,full;
    logic wr_bank,rd_bank,skip;
    logic [7:0] rows,input_row,output_row;
    logic [9:0] cols,wr_col,fetched,returned,held_col,limit;
    logic [4:0] pairs;
    logic [31:0] epsilon,scalar;
    logic [31:0] partial[16];
    logic held,fetch,consume,arithmetic,accumulate,capacity;
    logic [10:0] write_addr,read_addr;
    logic [159:0] source_q;
    logic [31:0] residual_q,delta_q,work_q;
    (* ram_style="block" *) logic [159:0] source[1120];
    (* ram_style="block" *) logic [31:0] residual[560],delta[560],work[560];
    logic [31:0] x,projected,filtered,gamma,beta;
    logic direct, bias_take, live_valid, saved_valid;
    logic [9:0] live_col, saved_col;
    logic [31:0] live_data, saved_data, saved_residual;
    assign {x,projected,filtered,gamma,beta}=source_q;
    assign write_addr=(wr_bank ? 11'd560 : 11'd0)+{1'b0,wr_col};
    // UNIT reads delta from a separate RAM. Reuse the now idle source port
    // for gamma, indexed by the in-order result, even when FP issue stalls.
    wire [9:0] src_column=state==UNIT ? returned : fetched;
    assign read_addr=(rd_bank ? 11'd560 : 11'd0)+{1'b0,src_column};
    assign cmd_ready=state==IDLE;
    // Local copy breaks work RAM -> output mux -> ordered comparator -> CE.
    // It never feeds output ready. Only the final range waits for the last
    // accepted word, overlapping the outstanding write acknowledgment.
    (* keep="true" *) logic [31:0] range_sample;
    logic sample_pending;
    always_ff @(posedge clk) begin
        range_sample<=m_data;
        sample_pending<=rst_n && m_valid && m_ready;
    end
    assign range_valid=state==RANGE && !sample_pending;
    assign s_ready=state!=IDLE && input_row<rows && !full[wr_bank];
    assign accumulate=state==MEAN_SUM || state==VAR_SUM;
    assign direct=state==BIAS || state==DRAIN_BIAS;
    assign arithmetic=state!=IDLE && state!=WAIT_ROW && state!=EMIT && state!=RANGE &&
                      state!=DRAIN_BIAS && state!=SQUARE && state!=GAIN;
    // The old value of an accumulator must be visible before the next channel on its lane issues.
    assign capacity=!accumulate || held_col-returned<10'd16;
    assign fp_valid=arithmetic && held && capacity;
    assign fp_result_ready=arithmetic && !(state==BIAS && saved_valid);
    assign bias_take=state==BIAS && fp_result_valid && fp_result_ready;
    assign m_valid=direct ? (saved_valid || live_valid) : (state==EMIT && held);
    assign m_data=direct ? (saved_valid ? saved_data : live_data) : work_q;
    assign m_residual=direct && saved_valid ? saved_residual : residual_q;
    assign m_residual_valid=m_valid && mode==NORM2;
    assign m_row=output_row;
    assign m_column=direct ? (saved_valid ? saved_col : live_col) : held_col;
    assign consume=(fp_valid && fp_ready) || (state==EMIT && m_valid && m_ready);
    assign fetch=(arithmetic || state==EMIT) && (!held || consume) && fetched<limit;

    function automatic logic [31:0] ordered(input logic [31:0] v);
        if (v[30:0]=='0) return 32'h80000000;
        return v[31] ? ~v : {1'b1,v[30:0]};
    endfunction
    always_comb begin
        fp_op=ADD;
        fp_a='0;
        fp_b='0;
        limit=cols;
        case(state)
            MIX: begin fp_a=projected; fp_b=filtered; end
            SKIP: begin fp_a=x; fp_b=residual_q; end
            MEAN_SUM,VAR_SUM: begin
                fp_a=partial[held_col[3:0]];
                fp_b=state==VAR_SUM ? work_q : (mode==NORM1 ? x : residual_q);
            end
            REDUCE_MEAN,REDUCE_VAR: begin
                limit={5'd0,pairs};
                fp_a=partial[{held_col[2:0],1'b0}];
                fp_b=partial[{held_col[2:0],1'b1}];
            end
            MEAN,VAR_AVG: begin
                limit=1; fp_op=DIV; fp_a=partial[0];
                fp_b=(cols==560) ? 32'h440c0000 : 32'h44000000;
            end
            DELTA: begin fp_op=SUB; fp_a=(mode==NORM1 ? x : residual_q); fp_b=scalar; end
            EPSILON: begin limit=1; fp_a=scalar; fp_b=epsilon; end
            SQRT: begin limit=1; fp_op=ROOT; fp_a=scalar; end
            INVERSE: begin limit=1; fp_op=DIV; fp_a=32'h3f800000; fp_b=scalar; end
            UNIT: begin fp_op=MUL; fp_a=delta_q; fp_b=scalar; end
            BIAS: begin fp_a=work_q; fp_b=beta; end
            FINAL_ADD: begin fp_a=x; fp_b=projected; end
            default: ;
        endcase
    end

    // DELTA and UNIT present already rounded words. One register pairs the
    // returned value with synchronous gamma. The side pipeline owns work RAM
    // unconditionally until its last result retires. Its m_ready is tied high,
    // so its input accepts every valid cycle without backpressure or a FIFO.
    wire main_return=fp_result_valid && fp_result_ready;
    wire side_accept=main_return && (state==DELTA || state==UNIT);
    logic side_valid, side_gain, side_ready, side_done;
    logic [31:0] side_value, side_result;
    logic [9:0] side_index;
    wire [31:0] side_rhs=side_gain ? gamma : side_value;
    wire side_last=side_done && side_index==cols-1'b1;
    always_ff @(posedge clk) begin
        side_valid<=rst_n && side_accept;
        side_gain<=state==UNIT;
        side_value<=fp_result;
        if (!rst_n || side_last) side_index<=0;
        else if (side_done) side_index<=side_index+1'b1;
    end
    vflow_retimed_fp_pipe #(.OP_MASK(3'b100)) side_mul (
        .clk,.rst_n,.s_valid(side_valid),.s_ready(side_ready),.s_op(2'd2),
        .s_a(side_value),.s_b(side_rhs),.m_valid(side_done),.m_ready(1'b1),.m_data(side_result));

    wire [9:0] residual_read_col=direct ? returned : fetched;
    wire [9:0] work_write_col=side_done ? side_index : returned;
    wire [31:0] work_write_data=side_done ? side_result : fp_result;
    always_ff @(posedge clk) begin
        if (s_valid && s_ready) source[write_addr]<={s_x,s_projected,s_filtered,s_gamma,s_beta};
        if (state==UNIT ? main_return : fetch) source_q<=source[read_addr];
        if (fetch) begin
            delta_q<=delta[fetched];
            work_q<=work[fetched];
        end
        // One read address and one enable allow a single true block RAM.
        if (bias_take || (fetch && !direct)) residual_q<=residual[residual_read_col];
        if (main_return && (state==MIX || state==SKIP)) residual[returned]<=fp_result;
        if (main_return && state==DELTA) delta[returned]<=fp_result;
        if (side_done || (main_return && state==FINAL_ADD)) work[work_write_col]<=work_write_data;
    end

    // The live register receives one bias result per clock. A saved register
    // catches the preceding tuple on the first blocked clock. Its occupancy
    // cuts the combinational return path from DDR ready to the arithmetic lane.
    always_ff @(posedge clk) begin
        if (!rst_n || !direct) begin
            live_valid<=0;
            saved_valid<=0;
        end else if (saved_valid) begin
            if (m_ready) saved_valid<=0;
        end else begin
            if (live_valid && !m_ready) begin
                saved_valid<=1;
                saved_col<=live_col;
                saved_data<=live_data;
                saved_residual<=residual_q;
            end
            live_valid<=bias_take;
            if (bias_take) begin
                live_data<=fp_result;
                live_col<=returned;
            end
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state<=IDLE; full<='0; wr_bank<=0; rd_bank<=0; wr_col<=0; input_row<=0;
            fetched<=0; returned<=0; held<=0; held_col<=0; output_row<=0;
            epsilon<=0; cols<=0; rows<=0; mode<=0; scalar<=0; pairs<=8;
            skip<=0; cmd_error<=0; range_lo<=0; range_hi<=0;
        end else begin
            cmd_error<=0;
            if (cmd_ready && cmd_valid) begin
                if (cmd_mode>FINAL || cmd_rows==0 || cmd_rows>192 ||
                    (cmd_input_width!=512 && cmd_input_width!=560)) cmd_error<=1;
                else begin
                    mode<=cmd_mode; rows<=cmd_rows; epsilon<=cmd_eps;
                    skip<=cmd_input_width==512; cols<=cmd_mode==NORM1 ? cmd_input_width : 10'd512;
                    wr_bank<=0; rd_bank<=0; full<=0; input_row<=0; output_row<=0; wr_col<=0;
                    range_lo<=cmd_mode==FINAL ? 32'h7f7fffff : 0;
                    range_hi<=cmd_mode==FINAL ? 32'hff7fffff : 0;
                    state<=WAIT_ROW;
                end
            end
            if (s_ready && s_valid) begin
                if (wr_col==cols-1'b1) begin
                    full[wr_bank]<=1; wr_bank<=~wr_bank; wr_col<=0; input_row<=input_row+1'b1;
                end else wr_col<=wr_col+1'b1;
            end
            if (state==WAIT_ROW && full[rd_bank]) begin
                for (int i=0;i<16;i++) partial[i]<=0;
                case (mode)
                    NORM1: state<=MEAN_SUM;
                    NORM2: state<=MIX;
                    default: state<=FINAL_ADD;
                endcase
            end
            if (consume) held<=0;
            if (fetch) begin held<=1; held_col<=fetched; fetched<=fetched+1'b1; end
            if (fp_result_valid && fp_result_ready) begin
                case (state)
                    MEAN_SUM,VAR_SUM: partial[returned[3:0]]<=fp_result;
                    REDUCE_MEAN,REDUCE_VAR: partial[returned[3:0]]<=fp_result;
                    MEAN,VAR_AVG,EPSILON,SQRT,INVERSE: scalar<=fp_result;
                    default: ;
                endcase
                if (returned!=limit-1'b1) returned<=returned+1'b1;
                else begin
                    returned<=0; fetched<=0; held<=0;
                    case (state)
                        MIX: state<=skip ? SKIP : MEAN_SUM;
                        SKIP: state<=MEAN_SUM;
                        MEAN_SUM: begin pairs<=8; state<=REDUCE_MEAN; end
                        VAR_SUM: begin pairs<=8; state<=REDUCE_VAR; end
                        REDUCE_MEAN,REDUCE_VAR: begin
                            if (pairs==1) state<=state==REDUCE_MEAN ? MEAN : VAR_AVG;
                            else pairs<=pairs>>1;
                        end
                        MEAN: state<=DELTA;
                        DELTA: state<=SQUARE;
                        VAR_AVG: state<=EPSILON;
                        EPSILON: state<=SQRT;
                        SQRT: state<=INVERSE;
                        INVERSE: state<=UNIT;
                        UNIT: state<=GAIN;
                        BIAS: state<=DRAIN_BIAS;
                        FINAL_ADD: state<=EMIT;
                        default: state<=IDLE;
                    endcase
                end
            end
            if (side_last && state==SQUARE) begin
                for (int i=0;i<16;i++) partial[i]<=0;
                state<=VAR_SUM;
            end
            if (side_last && state==GAIN) state<=BIAS;
            if (sample_pending) begin
                if (ordered(range_sample)<=ordered(range_lo)) range_lo<=range_sample;
                if (ordered(range_sample)>=ordered(range_hi)) range_hi<=range_sample;
            end
            if (m_valid && m_ready) begin
                if (m_column==cols-1'b1) begin
                    full[rd_bank]<=0; rd_bank<=~rd_bank; held<=0; fetched<=0;
                    if (output_row==rows-1'b1) state<=RANGE;
                    else begin output_row<=output_row+1'b1; state<=WAIT_ROW; end
                end
            end
            if (range_valid && range_ready) state<=IDLE;
        end
    end
endmodule
