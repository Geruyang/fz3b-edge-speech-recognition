// SANM normalization memory actor. Parameters are loaded once per transaction.
// All tensor commands cover contiguous four-float words; independent ports drain independently.
module sanm_norm_actor #(parameter bit EXTERNAL_FP=0)(
    input logic clk,rst_n,
    input logic cfg_valid,output logic cfg_ready,
    input logic cfg_second,input logic [7:0] cfg_rows,input logic [9:0] cfg_input_width,
    input logic [31:0] cfg_eps,cfg_gamma_base,cfg_beta_base,cfg_input_base,
    input logic [31:0] cfg_proj_base,cfg_filter_base,cfg_skip_base,cfg_output_base,
    output logic done_valid,input logic done_ready,
    output logic done_error,output logic [31:0] done_lo,done_hi,output logic progress,
    output logic fp_s_valid,input logic fp_s_ready,output logic [3:0] fp_s_op,
    output logic [31:0] fp_s_a,fp_s_b,input logic fp_m_valid,output logic fp_m_ready,
    input logic [31:0] fp_m_data,output logic fp_flush,
    `include "actor_mem_ports.svh"
);
    logic [6:0] local_rd_cmd_valid, chunk_rd_cmd_valid;
    logic [6:0] local_rd_cmd_ready, chunk_rd_cmd_ready;
    logic [6:0][31:0] local_rd_addr, chunk_rd_addr;
    logic [6:0][15:0] local_rd_beats, chunk_rd_beats;
    logic [6:0] local_rd_valid, chunk_rd_valid;
    logic [6:0] local_rd_ready, chunk_rd_ready;
    logic [6:0][127:0] local_rd_data, chunk_rd_data;
    logic [6:0] local_rd_last, chunk_rd_last;
    logic [6:0] local_rd_error, chunk_rd_error;
    logic [6:0] local_rd_done_valid, chunk_rd_done_valid;
    logic [6:0] local_rd_done_ready, chunk_rd_done_ready;
    logic [6:0] local_rd_done_error, chunk_rd_done_error;
    logic [6:0] local_wr_cmd_valid, chunk_wr_cmd_valid;
    logic [6:0] local_wr_cmd_ready, chunk_wr_cmd_ready;
    logic [6:0][31:0] local_wr_addr, chunk_wr_addr;
    logic [6:0][15:0] local_wr_beats, chunk_wr_beats;
    logic [6:0] local_wr_valid, chunk_wr_valid;
    logic [6:0] local_wr_ready, chunk_wr_ready;
    logic [6:0][127:0] local_wr_data, chunk_wr_data;
    logic [6:0][15:0] local_wr_strb, chunk_wr_strb;
    logic [6:0] local_wr_last, chunk_wr_last;
    logic [6:0] local_wr_done_valid, chunk_wr_done_valid;
    logic [6:0] local_wr_done_ready, chunk_wr_done_ready;
    logic [6:0] local_wr_done_error, chunk_wr_done_error;
    logic [6:0] chunk_fail_read,chunk_fail_write;
    typedef enum logic [2:0] {IDLE, GAMMA, BETA, START, EXECUTE, DRAIN, DONE} state_t;
    state_t state;
    logic second, use_input;
    logic [7:0] rows;
    logic [9:0] layer_width,width,in_col,param_index;
    logic [15:0] words;
    logic [31:0] epsilon,gbase,bbase,ibase,pbase,fbase,sbase,obase;
    logic [6:0] read_pending,read_active,write_pending,write_active;
    logic [6:0][15:0] reads,writes;
    logic [6:0] raw_valid,out_valid;
    logic [6:0][127:0] raw_buf,out_buf;
    logic [6:0][15:0] out_strb;
    logic [127:0] packed_norm,packed_skip;
    logic [127:0] next_norm,next_skip;
    (* ram_style="block" *) logic [31:0] gamma[560],beta[560];
    logic [31:0] gamma_q,beta_q;
    logic actor_reset,leaf_ready,leaf_error,sv,sr,mv,mr,range_valid,range_seen;
    logic [9:0] mcol;
    logic [31:0] out_value,skip_value,low,high;
    logic fpv,fpr,rv,rr;
    logic [3:0] op;
    logic [31:0] opa,opb,result;
    logic fault_event;
    assign cfg_ready=state==IDLE;
    assign done_valid=state==DONE;
    assign actor_reset=rst_n && state!=DRAIN && state!=DONE;
    // A cycle is counted once if any accepted bus, arithmetic or row transfer advances this operation.
    assign progress=(|(rd_cmd_valid & rd_cmd_ready)) || (|(wr_cmd_valid & wr_cmd_ready)) ||
                    (|(rd_valid & rd_ready)) || (|(wr_valid & wr_ready)) ||
                    (|(rd_done_valid & rd_done_ready)) || (|(wr_done_valid & wr_done_ready)) ||
                    (|(local_rd_cmd_valid & local_rd_cmd_ready)) || (|(local_wr_cmd_valid & local_wr_cmd_ready)) ||
                    (|(local_rd_valid & local_rd_ready)) || (|(local_wr_valid & local_wr_ready)) ||
                    (|(local_rd_done_valid & local_rd_done_ready)) || (|(local_wr_done_valid & local_wr_done_ready)) ||
                    (state==START && leaf_ready) || (sv && sr) || (mv && mr) ||
                    (fpv && fpr) || (rv && rr) || (range_valid && state==EXECUTE);
    assign sv=state==EXECUTE && (!use_input || raw_valid[0]) &&
              (!second || (raw_valid[4] && raw_valid[6]));
    assign mr=state==EXECUTE && (mcol[1:0]!=3 || (!out_valid[6] && (!second || !out_valid[5])));
    assign param_index=(sv && sr) ? ((in_col==width-1'b1) ? 0 : in_col+1'b1) : in_col;

    always_ff @(posedge clk) begin
        if (state==GAMMA && local_rd_valid[2] && local_rd_ready[2] && reads[2]<width)
            gamma[reads[2][9:0]]<=local_rd_data[2][31:0];
        if (state==BETA && local_rd_valid[2] && local_rd_ready[2] && reads[2]<width)
            beta[reads[2][9:0]]<=local_rd_data[2][31:0];
        gamma_q<=gamma[param_index];
        beta_q<=beta[param_index];
    end
    sanm_norm_rows rows_engine(.clk,.rst_n(actor_reset),.cmd_valid(state==START),.cmd_ready(leaf_ready),
        .cmd_mode({1'b0,second}),.cmd_input_width(layer_width),.cmd_rows(rows),.cmd_eps(epsilon),.cmd_error(leaf_error),
        .s_valid(sv),.s_ready(sr),.s_x(raw_buf[0][32*in_col[1:0]+:32]),
        .s_projected(raw_buf[6][32*in_col[1:0]+:32]),.s_filtered(raw_buf[4][32*in_col[1:0]+:32]),
        .s_gamma(gamma_q),.s_beta(beta_q),.m_valid(mv),.m_ready(mr),.m_data(out_value),
        .m_residual(skip_value),.m_residual_valid(),.m_row(),.m_column(mcol),
        .range_valid,.range_ready(state==EXECUTE),.range_lo(low),.range_hi(high),
        .fp_valid(fpv),.fp_ready(fpr),.fp_op(op),.fp_a(opa),.fp_b(opb),
        .fp_result_valid(rv),.fp_result_ready(rr),.fp_result(result));
    assign fp_s_valid=fpv; assign fp_s_op=op; assign fp_s_a=opa; assign fp_s_b=opb;
    assign fp_m_ready=rr; assign fp_flush=(state==DRAIN);
    if (EXTERNAL_FP) begin : g_external
        assign fpr=fp_s_ready;
        assign rv=fp_m_valid;
        assign result=fp_m_data;
    end else begin : g_local
        sanm_fp_lane #(.OP_MASK(10'h01f)) arithmetic(.clk,.rst_n(actor_reset),.s_valid(fpv),.s_ready(fpr),
            .s_op(op),.s_a(opa),.s_b(opb),.m_valid(rv),.m_ready(rr),.m_data(result));
    end

    always_comb begin
        local_rd_cmd_valid=read_pending; local_wr_cmd_valid=write_pending;
        local_rd_done_ready=read_active; local_wr_done_ready=write_active;
        local_rd_addr='0; local_wr_addr='0; local_rd_beats='0; local_wr_beats='0;
        local_rd_addr[0]=ibase; local_rd_addr[2]=(state==GAMMA ? gbase : bbase);
        local_rd_addr[4]=fbase; local_rd_addr[6]=pbase; local_wr_addr[5]=sbase; local_wr_addr[6]=obase;
        local_rd_beats[0]=words; local_rd_beats[2]={6'd0,width}; local_rd_beats[4]=words; local_rd_beats[6]=words;
        local_wr_beats[5]=words; local_wr_beats[6]=words;
        local_rd_ready='0;
        local_rd_ready[2]=read_active[2];
        foreach(local_rd_ready[p]) if (p==0 || p==4 || p==6)
            local_rd_ready[p]=read_active[p] && (state==DRAIN || !raw_valid[p]);
        local_wr_valid=out_valid & write_active;
        local_wr_data=out_buf; local_wr_strb=out_strb; local_wr_last='0;
        local_wr_last[5]=writes[5]==words-1'b1;
        local_wr_last[6]=writes[6]==words-1'b1;
        next_norm=packed_norm; next_skip=packed_skip;
        next_norm[32*mcol[1:0]+:32]=out_value;
        next_skip[32*mcol[1:0]+:32]=skip_value;
        fault_event=(|chunk_fail_read) || (|chunk_fail_write) || leaf_error || (|(local_wr_done_valid & local_wr_done_ready & local_wr_done_error));
        for (int p=0;p<7;p++) begin
            if (local_rd_valid[p] && local_rd_ready[p] &&
                (local_rd_error[p] || local_rd_last[p]!=(reads[p]==local_rd_beats[p]-1'b1))) fault_event=1;
            if (local_rd_done_valid[p] && local_rd_done_ready[p] &&
                (local_rd_done_error[p] || reads[p]!=local_rd_beats[p])) fault_event=1;
            if (local_wr_done_valid[p] && local_wr_done_ready[p] && writes[p]!=local_wr_beats[p]) fault_event=1;
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state<=IDLE; second<=0; read_pending<=0; read_active<=0; write_pending<=0; write_active<=0;
            out_valid<=0; raw_valid<=0; done_error<=0; done_lo<=0; done_hi<=0;
            in_col<=0; range_seen<=0; reads<='0; writes<='0; width<=0;
        end else begin
            for (int p=0;p<7;p++) begin
                if (local_rd_cmd_valid[p] && local_rd_cmd_ready[p]) begin read_pending[p]<=0; read_active[p]<=1; end
                if (local_wr_cmd_valid[p] && local_wr_cmd_ready[p]) begin write_pending[p]<=0; write_active[p]<=1; end
                if (local_rd_done_valid[p] && local_rd_done_ready[p]) read_active[p]<=0;
                if (local_wr_done_valid[p] && local_wr_done_ready[p]) begin write_active[p]<=0; out_valid[p]<=0; end
                if (local_rd_valid[p] && local_rd_ready[p]) begin
                    reads[p]<=reads[p]+1'b1;
                    if (p==0 || p==4 || p==6) begin raw_buf[p]<=local_rd_data[p]; raw_valid[p]<=1; end
                end
                if (local_wr_valid[p] && local_wr_ready[p]) begin writes[p]<=writes[p]+1'b1; out_valid[p]<=0; end
            end
            case(state)
                IDLE: if (cfg_valid) begin
                    done_error<=0; done_lo<=0; done_hi<=0; in_col<=0; range_seen<=0;
                    raw_valid<=0; out_valid<=0; reads<='0; writes<='0;
                    second<=cfg_second; layer_width<=cfg_input_width; rows<=cfg_rows; epsilon<=cfg_eps;
                    width<=cfg_second ? 10'd512 : cfg_input_width;
                    words<=({8'd0,cfg_rows}<<7)+((!cfg_second && cfg_input_width==560) ?
                            (({8'd0,cfg_rows}<<3)+({8'd0,cfg_rows}<<2)) : 16'd0);
                    use_input<=!cfg_second || cfg_input_width==512;
                    gbase<=cfg_gamma_base; bbase<=cfg_beta_base; ibase<=cfg_input_base;
                    pbase<=cfg_proj_base; fbase<=cfg_filter_base; sbase<=cfg_skip_base; obase<=cfg_output_base;
                    if (cfg_rows==0 || cfg_rows>192 || (cfg_input_width!=512 && cfg_input_width!=560)) begin
                        done_error<=1; state<=DONE;
                    end else begin
                        read_pending[2]<=1; state<=GAMMA;
                    end
                end
                GAMMA: if (local_rd_done_valid[2] && local_rd_done_ready[2] && !fault_event) begin
                    reads[2]<=0; read_pending[2]<=1; state<=BETA;
                end
                BETA: if (local_rd_done_valid[2] && local_rd_done_ready[2] && !fault_event) state<=START;
                START: if (leaf_ready) begin
                    read_pending[0]<=use_input; read_pending[4]<=second; read_pending[6]<=second;
                    write_pending[5]<=second; write_pending[6]<=1; state<=EXECUTE;
                end
                EXECUTE: begin
                    if (sv && sr) begin
                        if (in_col[1:0]==3) raw_valid<=0;
                        in_col<=(in_col==width-1'b1) ? 0 : in_col+1'b1;
                    end
                    if (mv && mr) begin
                        packed_norm<=next_norm; packed_skip<=next_skip;
                        if (mcol[1:0]==3) begin
                            out_buf[6]<=next_norm; out_strb[6]<=16'hffff; out_valid[6]<=1;
                            if (second) begin out_buf[5]<=next_skip; out_strb[5]<=16'hffff; out_valid[5]<=1; end
                        end
                    end
                    if (range_valid) begin done_lo<=low; done_hi<=high; range_seen<=1; end
                    if (range_seen && !(|{read_pending,read_active,write_pending,write_active})) state<=DONE;
                end
                DRAIN: begin
                    // Keep presented commands and stalled W beats stable. Fill unproduced beats with zero strobes.
                    for (int p=5;p<=6;p++) if (write_active[p] && !out_valid[p] &&
                        !local_wr_done_valid[p] && writes[p]<words) begin
                        out_valid[p]<=1; out_buf[p]<=0; out_strb[p]<=0;
                    end
                    if (!(|{read_pending,read_active,write_pending,write_active})) state<=DONE;
                end
                DONE: if (done_ready) state<=IDLE;
                default: state<=IDLE;
            endcase
            if (fault_event && state!=DRAIN) begin done_error<=1; state<=DRAIN; end
        end
    end

    // Independent, bounded reservations prevent cross-port head-of-line cycles on shared HP0.
    for (genvar p=0;p<7;p++) begin : g_chunk
        if (p==0 || p==4 || p==6) begin : g_read
            sanm_norm_chunk_read chunk(
                .clk,.rst_n,.abort_work(fp_flush || fault_event),.fault(chunk_fail_read[p]),
                .s_cmd_valid(second && local_rd_cmd_valid[p]),.m_cmd_valid(chunk_rd_cmd_valid[p]),
                .s_cmd_ready(chunk_rd_cmd_ready[p]),.m_cmd_ready(rd_cmd_ready[p]),
                .s_addr(local_rd_addr[p]),.m_addr(chunk_rd_addr[p]),
                .s_beats(local_rd_beats[p]),.m_beats(chunk_rd_beats[p]),
                .s_valid(chunk_rd_valid[p]),.m_valid(rd_valid[p]),
                .s_ready(local_rd_ready[p]),.m_ready(chunk_rd_ready[p]),
                .s_data(chunk_rd_data[p]),.m_data(rd_data[p]),
                .s_last(chunk_rd_last[p]),.m_last(rd_last[p]),
                .s_error(chunk_rd_error[p]),.m_error(rd_error[p]),
                .s_done_valid(chunk_rd_done_valid[p]),.m_done_valid(rd_done_valid[p]),
                .s_done_ready(local_rd_done_ready[p]),.m_done_ready(chunk_rd_done_ready[p]),
                .s_done_error(chunk_rd_done_error[p]),.m_done_error(rd_done_error[p]));
            assign rd_cmd_valid[p]=second ? chunk_rd_cmd_valid[p] : local_rd_cmd_valid[p];
            assign local_rd_cmd_ready[p]=second ? chunk_rd_cmd_ready[p] : rd_cmd_ready[p];
            assign rd_addr[p]=second ? chunk_rd_addr[p] : local_rd_addr[p];
            assign rd_beats[p]=second ? chunk_rd_beats[p] : local_rd_beats[p];
            assign local_rd_valid[p]=second ? chunk_rd_valid[p] : rd_valid[p];
            assign rd_ready[p]=second ? chunk_rd_ready[p] : local_rd_ready[p];
            assign local_rd_data[p]=second ? chunk_rd_data[p] : rd_data[p];
            assign local_rd_last[p]=second ? chunk_rd_last[p] : rd_last[p];
            assign local_rd_error[p]=second ? chunk_rd_error[p] : rd_error[p];
            assign local_rd_done_valid[p]=second ? chunk_rd_done_valid[p] : rd_done_valid[p];
            assign rd_done_ready[p]=second ? chunk_rd_done_ready[p] : local_rd_done_ready[p];
            assign local_rd_done_error[p]=second ? chunk_rd_done_error[p] : rd_done_error[p];
        end else begin : bypass_read
            assign chunk_fail_read[p]=1'b0;
            assign rd_cmd_valid[p]=local_rd_cmd_valid[p];
            assign local_rd_cmd_ready[p]=rd_cmd_ready[p];
            assign rd_addr[p]=local_rd_addr[p];
            assign rd_beats[p]=local_rd_beats[p];
            assign local_rd_valid[p]=rd_valid[p];
            assign rd_ready[p]=local_rd_ready[p];
            assign local_rd_data[p]=rd_data[p];
            assign local_rd_last[p]=rd_last[p];
            assign local_rd_error[p]=rd_error[p];
            assign local_rd_done_valid[p]=rd_done_valid[p];
            assign rd_done_ready[p]=local_rd_done_ready[p];
            assign local_rd_done_error[p]=rd_done_error[p];
        end
        if (p==5 || p==6) begin : g_write
            sanm_norm_chunk_write chunk(
                .clk,.rst_n,.abort_work(fp_flush || fault_event),.fault(chunk_fail_write[p]),
                .s_cmd_valid(second && local_wr_cmd_valid[p]),.m_cmd_valid(chunk_wr_cmd_valid[p]),
                .s_cmd_ready(chunk_wr_cmd_ready[p]),.m_cmd_ready(wr_cmd_ready[p]),
                .s_addr(local_wr_addr[p]),.m_addr(chunk_wr_addr[p]),
                .s_beats(local_wr_beats[p]),.m_beats(chunk_wr_beats[p]),
                .s_valid(local_wr_valid[p]),.m_valid(chunk_wr_valid[p]),
                .s_ready(chunk_wr_ready[p]),.m_ready(wr_ready[p]),
                .s_data(local_wr_data[p]),.m_data(chunk_wr_data[p]),
                .s_strb(local_wr_strb[p]),.m_strb(chunk_wr_strb[p]),
                .s_last(local_wr_last[p]),.m_last(chunk_wr_last[p]),
                .s_done_valid(chunk_wr_done_valid[p]),.m_done_valid(wr_done_valid[p]),
                .s_done_ready(local_wr_done_ready[p]),.m_done_ready(chunk_wr_done_ready[p]),
                .s_done_error(chunk_wr_done_error[p]),.m_done_error(wr_done_error[p]));
            assign wr_cmd_valid[p]=second ? chunk_wr_cmd_valid[p] : local_wr_cmd_valid[p];
            assign local_wr_cmd_ready[p]=second ? chunk_wr_cmd_ready[p] : wr_cmd_ready[p];
            assign wr_addr[p]=second ? chunk_wr_addr[p] : local_wr_addr[p];
            assign wr_beats[p]=second ? chunk_wr_beats[p] : local_wr_beats[p];
            assign wr_valid[p]=second ? chunk_wr_valid[p] : local_wr_valid[p];
            assign local_wr_ready[p]=second ? chunk_wr_ready[p] : wr_ready[p];
            assign wr_data[p]=second ? chunk_wr_data[p] : local_wr_data[p];
            assign wr_strb[p]=second ? chunk_wr_strb[p] : local_wr_strb[p];
            assign wr_last[p]=second ? chunk_wr_last[p] : local_wr_last[p];
            assign local_wr_done_valid[p]=second ? chunk_wr_done_valid[p] : wr_done_valid[p];
            assign wr_done_ready[p]=second ? chunk_wr_done_ready[p] : local_wr_done_ready[p];
            assign local_wr_done_error[p]=second ? chunk_wr_done_error[p] : wr_done_error[p];
        end else begin : bypass_write
            assign chunk_fail_write[p]=1'b0;
            assign wr_cmd_valid[p]=local_wr_cmd_valid[p];
            assign local_wr_cmd_ready[p]=wr_cmd_ready[p];
            assign wr_addr[p]=local_wr_addr[p];
            assign wr_beats[p]=local_wr_beats[p];
            assign wr_valid[p]=local_wr_valid[p];
            assign local_wr_ready[p]=wr_ready[p];
            assign wr_data[p]=local_wr_data[p];
            assign wr_strb[p]=local_wr_strb[p];
            assign wr_last[p]=local_wr_last[p];
            assign local_wr_done_valid[p]=wr_done_valid[p];
            assign wr_done_ready[p]=local_wr_done_ready[p];
            assign local_wr_done_error[p]=wr_done_error[p];
        end
    end
endmodule

// One bank holds a full offered command. No accepted R beat needs another
// stream or a consuming arithmetic operation in order to find storage.
module sanm_norm_chunk_read (
    input logic clk,rst_n,abort_work,output logic fault,
    input logic s_cmd_valid,output logic s_cmd_ready,input logic [31:0] s_addr,input logic [15:0] s_beats,
    output logic s_valid,input logic s_ready,output logic [127:0] s_data,output logic s_last,s_error,
    output logic s_done_valid,input logic s_done_ready,output logic s_done_error,
    output logic m_cmd_valid,input logic m_cmd_ready,output logic [31:0] m_addr,output logic [15:0] m_beats,
    input logic m_valid,output logic m_ready,input logic [127:0] m_data,input logic m_last,m_error,
    input logic m_done_valid,output logic m_done_ready,input logic m_done_error
);
    typedef enum logic [2:0] {IDLE, PLAN, OFFER, FILL, SERVE, RETIRE} state_t;
    state_t state;
    (* ram_style="distributed" *) logic [127:0] bank[16];
    logic [31:0] address;
    logic [15:0] remain;
    logic [4:0] count,filled;
    logic [3:0] index_word;
    logic failed;
    // Check the whole request, including the first byte beyond its end,
    // before converting it to a set of individually valid short requests.
    wire [16:0] end_in_bank={1'b0,s_addr[19:4]}+{1'b0,s_beats};
    wire bad_extent=s_addr[31:30]!=0 || s_addr[3:0]!=0 || s_beats==0 ||
                    ((&s_addr[29:20]) && end_in_bank>17'h10000);
    assign s_cmd_ready=state==IDLE && rst_n;
    assign s_valid=state==SERVE;
    assign s_data=bank[index_word];
    assign s_last=(remain<=16 && {1'b0,index_word}+5'd1==count);
    assign s_error=1'b0;
    assign s_done_valid=state==RETIRE;
    assign s_done_error=failed;
    assign m_cmd_valid=state==OFFER;
    assign m_addr=address;
    assign m_beats={11'b0,count};
    assign m_ready=state==FILL;
    assign m_done_ready=state==FILL;
    wire take=m_valid && m_ready;
    wire completed=m_done_valid && m_done_ready;
    wire [5:0] observed={1'b0,filled}+6'(take);
    assign fault=(s_cmd_valid && s_cmd_ready && bad_extent) ||
                 (take && (m_error || filled>=count || m_last!=(filled+5'd1==count))) ||
                 (completed && (m_done_error || observed!={1'b0,count}));

    always_ff @(posedge clk) begin
        if (take && filled<count) bank[filled[3:0]]<=m_data;
        if (!rst_n) begin
            state<=IDLE;
            failed<=0;
        end else begin
            if (state!=IDLE && state!=RETIRE && abort_work) failed<=1;
            case (state)
                IDLE: if (s_cmd_valid && s_cmd_ready) begin
                    remain<=s_beats; address<=s_addr;
                    failed<=bad_extent || abort_work;
                    state<=(bad_extent || abort_work) ? RETIRE : PLAN;
                end
                PLAN: begin
                    count<=remain>=16 ? 5'd16 : remain[4:0];
                    filled<=0; index_word<=0;
                    state<=abort_work || failed ? RETIRE : OFFER;
                end
                OFFER: if (m_cmd_ready) state<=FILL;
                FILL: begin
                    if (take && filled<count) filled<=filled+5'd1;
                    if (completed) state<=abort_work || failed || fault ? RETIRE : SERVE;
                end
                SERVE: if (s_ready) begin
                    // Keep the presented data unchanged during a downstream stall.
                    if (abort_work || failed) state<=RETIRE;
                    else if ({1'b0,index_word}+5'd1==count) begin
                        address<=address+32'd256;
                        remain<=remain-16'd16;
                        state<=remain<=16 ? RETIRE : PLAN;
                    end else index_word<=index_word+4'd1;
                end
                RETIRE: if (s_done_ready) state<=IDLE;
                default: state<=IDLE;
            endcase
        end
    end
endmodule

// Two independent 16-beat banks. Every offered command owns an entire bank,
// including the final partial burst. Acquire and retire in strict FIFO order.
// Only the read bank can be in flight, and it is not released until its B.
module sanm_norm_chunk_write (
    input logic clk,rst_n,abort_work,output logic fault,
    input logic s_cmd_valid,output logic s_cmd_ready,input logic [31:0] s_addr,input logic [15:0] s_beats,
    input logic s_valid,output logic s_ready,input logic [127:0] s_data,input logic [15:0] s_strb,input logic s_last,
    output logic s_done_valid,input logic s_done_ready,output logic s_done_error,
    output logic m_cmd_valid,input logic m_cmd_ready,output logic [31:0] m_addr,output logic [15:0] m_beats,
    output logic m_valid,input logic m_ready,output logic [127:0] m_data,output logic [15:0] m_strb,
    output logic m_last,input logic m_done_valid,output logic m_done_ready,input logic m_done_error
);
    typedef enum logic [2:0] {IDLE, WAIT_BANK, OFFER, SEND, WAIT_B, RETIRE} state_t;
    state_t state;
    (* ram_style="distributed" *) logic [127:0] bank[32];
    logic [31:0] address;
    logic [15:0] to_fill;
    logic [1:0] full, terminal;
    logic [3:0] last_index[2];
    logic wr_bank, rd_bank, failed, zero_strobe;
    logic [3:0] wr_index, rd_index;
    wire [16:0] end_in_bank={1'b0,s_addr[19:4]}+{1'b0,s_beats};
    wire bad_extent=s_addr[31:30]!=0 || s_addr[3:0]!=0 || s_beats==0 ||
                    ((&s_addr[29:20]) && end_in_bank>17'h10000);
    assign s_cmd_ready=state==IDLE && rst_n;
    assign s_ready=state!=IDLE && state!=RETIRE && !failed && !full[wr_bank] && to_fill!=0;
    assign s_done_valid=state==RETIRE;
    assign s_done_error=failed;
    assign m_cmd_valid=state==OFFER;
    assign m_addr=address;
    assign m_beats={12'd0,last_index[rd_bank]}+16'd1;
    assign m_valid=state==SEND;
    assign m_data=bank[{rd_bank,rd_index}];
    assign m_strb={16{!zero_strobe}};
    assign m_last=rd_index==last_index[rd_bank];
    assign m_done_ready=state==SEND || state==WAIT_B;
    wire take=s_valid && s_ready;
    wire retire_beat=m_valid && m_ready;
    wire complete=m_done_valid && m_done_ready;
    wire last_input=to_fill==16'd1;
    assign fault=(s_cmd_valid && s_cmd_ready && bad_extent) ||
                 (take && (s_last!=last_input || s_strb!=16'hffff)) ||
                 (complete && (m_done_error || (state==SEND && !(m_ready && m_last))));

    always_ff @(posedge clk) begin
        if (take) bank[{wr_bank,wr_index}]<=s_data;
        if (!rst_n) begin
            state<=IDLE;
            full<=0; failed<=0; zero_strobe<=0;
            wr_bank<=0; rd_bank<=0; wr_index<=0; rd_index<=0; to_fill<=0;
        end else begin
            if (state!=IDLE && state!=RETIRE && (abort_work || fault)) failed<=1;
            // Never change the strobe of a presented, stalled W beat.
            if (state!=SEND || m_ready) zero_strobe<=abort_work || failed || fault;
            if (take) begin
                to_fill<=to_fill-1'b1;
                wr_index<=wr_index+1'b1;
                if (&wr_index || last_input) begin
                    full[wr_bank]<=1;
                    last_index[wr_bank]<=wr_index;
                    terminal[wr_bank]<=last_input;
                    wr_bank<=~wr_bank;
                end
            end
            case (state)
                IDLE: if (s_cmd_valid && s_cmd_ready) begin
                    address<=s_addr; to_fill<=s_beats;
                    wr_bank<=0; rd_bank<=0; wr_index<=0; rd_index<=0; full<=0;
                    failed<=bad_extent || abort_work;
                    state<=(bad_extent || abort_work) ? RETIRE : WAIT_BANK;
                end
                WAIT_BANK: if (abort_work || failed || fault) state<=RETIRE;
                           else if (full[rd_bank]) state<=OFFER;
                OFFER: if (m_cmd_ready) state<=SEND;
                SEND: if (retire_beat) begin
                    if (m_last) state<=WAIT_B;
                    else rd_index<=rd_index+1'b1;
                end
                WAIT_B: ;
                RETIRE: if (s_done_ready) state<=IDLE;
                default: state<=IDLE;
            endcase
            if (complete) begin
                full[rd_bank]<=0;
                rd_bank<=~rd_bank;
                rd_index<=0;
                address<=address+32'd256;
                state<=(abort_work || failed || fault || terminal[rd_bank]) ? RETIRE : WAIT_BANK;
            end
        end
    end
endmodule
