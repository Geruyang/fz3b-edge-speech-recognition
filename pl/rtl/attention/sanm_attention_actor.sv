module sanm_attention_actor #(parameter int VARIANT=2) (
    input logic clk,rst_n,cfg_valid, output logic cfg_ready,
    input logic [31:0] cfg_epoch,cfg_qkv_base,cfg_context_base,cfg_workspace_base,
    input logic [7:0] cfg_rows,cfg_valid_rows,
    input logic ticket_valid, output logic ticket_ready, input logic [31:0] ticket_epoch,ticket_absmax,
    input logic [3:0] ticket_plane,
    output logic range_valid,input logic range_ready, output logic [1:0] range_head,
    output logic [31:0] range_lo,range_hi, output logic done_valid,input logic done_ready,
    output logic done_error,progress,
    `include "actor_mem_ports.svh"
);
    localparam int WS=3, CTX=5, QKV=6;
    localparam logic [31:0] EXTENT_OFFSET=32'd1179648;
    typedef enum logic [1:0]{IDLE,RUN,FAIL,COMPLETE} job_t;
    typedef enum logic [2:0]{TICKET,EXT_CMD,EXT_READ,LOAD,LOADING,LOADED_ALL} fetch_t;
    typedef enum logic [2:0]{WAIT_HEAD,REQUEST_ROW,SEND_ROW,WAIT_B,SEND_RANGE} store_t;
    job_t job;
    fetch_t fetch;
    store_t store;
    logic [7:0] rows,keys,write_row;
    logic [31:0] epoch,qkv_base,context_base,workspace_base,extent;
    logic [1:0] filling,working,operand;
    logic [1:0] full;
    logic [1:0][31:0] qscale,dotscale,valuescale;
    logic range_pending,extent_seen,write_pending,ext_cmd_stalled,wr_cmd_stalled,range_stalled;
    logic [4:0] write_word;
    logic [31:0] low,high;
    wire [3:0] plane={operand,filling};
    wire halted=job==FAIL;
    wire engine_rst_n = rst_n && job!=IDLE && job!=COMPLETE;
    wire invalid_cfg=(cfg_rows==0 || cfg_rows>192 || cfg_valid_rows==0 ||
        cfg_valid_rows>cfg_rows || |cfg_qkv_base[3:0] || |cfg_context_base[3:0] ||
        (VARIANT==0 && |cfg_workspace_base[1:0]) ||
        ({1'b0,cfg_qkv_base}+({25'd0,cfg_rows}<<12)+({25'd0,cfg_rows}<<11)>33'h100000000) ||
        ({1'b0,cfg_context_base}+({25'd0,cfg_rows}<<11)>33'h100000000) ||
        (VARIANT==0 && {1'b0,cfg_workspace_base}+33'd1179696>33'h100000000));

    function automatic logic valid_extent(input logic [31:0] v);
        valid_extent=v[30:23]!=8'hff && (!v[31] || v[30:0]==0);
    endfunction
    assign cfg_ready=rst_n && job==IDLE;
    assign done_valid=job==COMPLETE;
    assign ticket_ready=job==RUN && fetch==TICKET && !full[filling[0]];
    wire take_ticket=ticket_valid && ticket_ready;
    wire bad_ticket=ticket_epoch!=epoch || ticket_plane!=(VARIANT==0 ? {2'd0,filling}:plane) ||
                    (VARIANT!=0 && !valid_extent(ticket_absmax));
    wire bad_extent=rd_valid[WS] && rd_ready[WS] &&
                    (!rd_last[WS] || rd_error[WS] || !valid_extent(rd_data[WS][31:0]) || extent_seen);

    logic lg_cmd,lg_ready,lg_receipt_ready,lg_busy,lg_done,lg_err,lg_progress,ram_we;
    logic [31:0] lg_addr,lg_scale;
    logic [9:0] write_addr;
    logic [255:0] write_data;
    sanm_attention_loader loader(.clk,.rst_n(engine_rst_n),.halt(halted),
        .start(job==RUN && fetch==LOAD),.operand,.plane,.rows,.extent,.q_scale(qscale[filling[0]]),
        .base(qkv_base),.busy(lg_busy),.done(lg_done),.error(lg_err),.progress(lg_progress),.plane_scale(lg_scale),
        .rd_cmd_valid(lg_cmd),.rd_cmd_ready(rd_cmd_ready[QKV]),.rd_addr(lg_addr),
        .rd_valid(rd_valid[QKV]),.rd_ready(lg_ready),.rd_data(rd_data[QKV]),
        .rd_last(rd_last[QKV]),.rd_error(rd_error[QKV]),
        .rd_done_valid(rd_done_valid[QKV]),.rd_done_error(rd_done_error[QKV]),.rd_done_ready(lg_receipt_ready),
        .mem_we(ram_we),.mem_addr(write_addr),.mem_word(write_data));
    logic [2:0][9:0] read_addr;
    logic [1:0][2:0][255:0] ram_out;
    for(genvar bank=0;bank<2;bank++)begin:g_bank
        for(genvar port=0;port<3;port++)begin:g_plane
            wire write_en=ram_we && filling[0]==1'(bank) && operand==2'(port);
            wire read_en=store!=WAIT_HEAD && working[0]==1'(bank);
            sanm_attention_ram #(.PACKED_GUARD(VARIANT==2)) ram(.clk,.en(write_en||read_en),
              .we(write_en),.address(write_en?write_addr:read_addr[port]),.din(write_data),.dout(ram_out[bank][port]));
        end
    end
    logic h_start,h_ready,h_valid,h_take,h_progress;
    logic [127:0] h_data;
    assign h_start=job==RUN && store==WAIT_HEAD && full[working[0]];
    sanm_attention_head head(.clk,.rst_n(engine_rst_n),.cfg_valid(h_start),.cfg_ready(h_ready),
        .cfg_rows(rows),.cfg_keys(keys),.cfg_score_scale(dotscale[working[0]]),.cfg_value_scale(valuescale[working[0]]),
        .q_addr(read_addr[0]),.k_addr(read_addr[1]),.v_addr(read_addr[2]),
        .q_data(ram_out[working[0]][0]),.k_data(ram_out[working[0]][1]),.v_data(ram_out[working[0]][2]),
        .out_valid(h_valid),.out_ready(h_take),.out_data(h_data),.progress(h_progress));
    wire wcmd=wr_cmd_valid[CTX] && wr_cmd_ready[CTX];
    wire wbeat=wr_valid[CTX] && wr_ready[CTX];
    wire wdone=wr_done_valid[CTX] && wr_done_ready[CTX];
    wire extcmd=rd_cmd_valid[WS] && rd_cmd_ready[WS];
    wire extbeat=rd_valid[WS] && rd_ready[WS];
    wire extdone=rd_done_valid[WS] && rd_done_ready[WS];
    logic retired_valid;
    logic [1:0] retired_head;
    logic [12:0] retired_seq;
    // SEND_RANGE already requires a successful final write completion. Also wait
    // for the last accepted word of that same head to reach the range registers.
    wire final_range_retired = retired_valid && retired_head==working &&
                               retired_seq=={write_row,5'd31};
    assign range_valid=(job==RUN || (halted && range_stalled)) && store==SEND_RANGE && final_range_retired;
    assign range_head=working;
    assign range_lo=low;
    assign range_hi=high;
    assign h_take=(job==RUN || halted) && store==SEND_ROW && wr_ready[CTX];
    assign progress=lg_progress || h_progress;
    always_comb begin
        rd_cmd_valid='0;rd_addr='0;rd_beats='0;rd_ready='0;rd_done_ready='0;
        rd_cmd_valid[QKV]=lg_cmd;rd_addr[QKV]=lg_addr;rd_beats[QKV]=32;
        rd_ready[QKV]=lg_ready;rd_done_ready[QKV]=lg_receipt_ready;
        if(VARIANT==0)begin
            rd_cmd_valid[WS]=(job==RUN || (halted && ext_cmd_stalled)) && fetch==EXT_CMD;
            rd_addr[WS]=workspace_base+EXTENT_OFFSET+({28'd0,plane}<<2);rd_beats[WS]=1;
            rd_ready[WS]=range_pending;
            rd_done_ready[WS]=range_pending;
        end
        wr_cmd_valid='0;wr_addr='0;wr_beats='0;wr_valid='0;wr_data='0;
        wr_strb='0;wr_last='0;wr_done_ready='0;
        wr_cmd_valid[CTX]=(job==RUN || (halted && wr_cmd_stalled)) && store==REQUEST_ROW;
        wr_addr[CTX]=context_base+({24'd0,write_row}<<11)+({30'd0,working}<<9);
        wr_beats[CTX]=32;wr_valid[CTX]=(job==RUN || halted) && store==SEND_ROW && h_valid;
        wr_data[CTX]=h_data;wr_strb[CTX]=16'hffff;wr_last[CTX]=write_word==31;
        wr_done_ready[CTX]=write_pending;
    end
    wire ext_bad_done=extdone && (rd_done_error[WS] || !(extent_seen || extbeat));
    wire fault=(take_ticket && bad_ticket) || bad_extent || ext_bad_done ||
               (lg_done && lg_err) || (wdone && (wr_done_error[CTX] ||
                    (store!=WAIT_B && !(wbeat && write_word==31))));
    sanm_attention_extrema4 extrema (
        .clk, .rst_n, .start(h_start && h_ready), .cancel(job!=RUN || fault),
        .head(working), .beat_valid(wbeat), .beat_head(working),
        .beat_seq({write_row,write_word}), .beat_data(h_data),
        .retired_valid, .retired_head, .retired_seq, .low, .high
    );
    always_ff @(posedge clk)begin
        if(!rst_n)begin
            job<=IDLE;store<=WAIT_HEAD;fetch<=TICKET;range_pending<=0;write_pending<=0;done_error<=0;
            ext_cmd_stalled<=0;wr_cmd_stalled<=0;range_stalled<=0;
        end
        else begin
            // CMD valid is irrevocable once visible to a backpressured arbiter.
            // A later fault drains that exact command and starts no new ones.
            ext_cmd_stalled<=rd_cmd_valid[WS] && !rd_cmd_ready[WS];
            wr_cmd_stalled<=wr_cmd_valid[CTX] && !wr_cmd_ready[CTX];
            range_stalled<=range_valid && !range_ready;
            if(cfg_ready && cfg_valid)begin
                job<=invalid_cfg ? COMPLETE : RUN;done_error<=invalid_cfg;
                fetch<=TICKET;store<=WAIT_HEAD;filling<=0;working<=0;operand<=0;full<=0;
                rows<=cfg_rows;keys<=cfg_valid_rows;epoch<=cfg_epoch;qkv_base<=cfg_qkv_base;
                workspace_base<=cfg_workspace_base;context_base<=cfg_context_base;extent_seen<=0;
            end
            if(job==RUN)begin
                if(take_ticket && !bad_ticket)begin
                    if(VARIANT==0)fetch<=EXT_CMD;
                    else begin extent<=ticket_absmax;fetch<=LOAD;end
                end
                if(extcmd)begin fetch<=EXT_READ;extent_seen<=0;end
                if(extbeat)begin extent_seen<=1;extent<=rd_data[WS][31:0];end
                if(extdone && !ext_bad_done)fetch<=LOAD;
                if(fetch==LOAD)fetch<=LOADING;
                if(fetch==LOADING && lg_done && !lg_err)begin
                    case(operand)
                        0:qscale[filling[0]]<=lg_scale;
                        1:dotscale[filling[0]]<=lg_scale;
                        default:valuescale[filling[0]]<=lg_scale;
                    endcase
                    if(operand==2)begin
                        full[filling[0]]<=1;operand<=0;filling<=filling+1'b1;
                        fetch<=filling==3 ? LOADED_ALL:TICKET;
                    end else begin operand<=operand+1'b1;fetch<=VARIANT==0 ? EXT_CMD:TICKET;end
                end
                if(h_start && h_ready)begin write_row<=0;store<=REQUEST_ROW;end
                if(wdone && !wr_done_error[CTX])begin
                    if(write_row+1'b1==rows)store<=SEND_RANGE;
                    else begin write_row<=write_row+1'b1;store<=REQUEST_ROW;end
                end
                if(range_valid && range_ready)begin
                    full[working[0]]<=0;working<=working+1'b1;store<=WAIT_HEAD;
                    if(working==3)job<=COMPLETE;
                end
                if(fault)begin job<=FAIL;done_error<=1;end
            end
            if((job==RUN || halted) && wbeat)begin
                write_word<=write_word+1'b1;
                if(write_word==31 && !wdone)store<=WAIT_B;
            end
            if(extcmd)range_pending<=1;
            if(extdone)range_pending<=0;
            if(wcmd)begin write_pending<=1;store<=SEND_ROW;write_word<=0;end
            if(wdone)write_pending<=0;
            if(halted && !range_pending && !write_pending && !lg_busy &&
               !ext_cmd_stalled && !wr_cmd_stalled && !range_stalled)job<=COMPLETE;
            if(job==COMPLETE && done_ready)job<=IDLE;
        end
    end
endmodule

// One four-lane word may be accepted each clock. E0 encodes order keys, E1
// compares adjacent lanes, E2 compares the two pairs, E3 retires in order.
module sanm_attention_extrema4 (
    input logic clk, rst_n, start, cancel, input logic [1:0] head,
    input logic beat_valid, input logic [1:0] beat_head, input logic [12:0] beat_seq,
    input logic [127:0] beat_data,
    output logic retired_valid, output logic [1:0] retired_head,
    output logic [12:0] retired_seq, output logic [31:0] low, high
);
    typedef struct packed {
        logic [31:0] rank;
        logic negative_zero;
    } value_t;
    typedef struct packed {
        logic [1:0] head;
        logic [12:0] seq;
    } tag_t;
    localparam value_t POS_ZERO = {32'h80000000,1'b0};
    function automatic value_t encode(input logic [31:0] word);
        value_t value;
        value.negative_zero = word == 32'h80000000;
        value.rank = value.negative_zero ? 32'h80000000 :
                     (word[31] ? ~word : (word ^ 32'h80000000));
        return value;
    endfunction
    function automatic logic [31:0] decode(input value_t value);
        if (value.negative_zero) return 32'h80000000;
        return value.rank[31] ? (value.rank ^ 32'h80000000) : ~value.rank;
    endfunction
    function automatic value_t smaller(input value_t earlier, later);
        return earlier.rank < later.rank ? earlier : later;
    endfunction
    function automatic value_t larger(input value_t earlier, later);
        return earlier.rank > later.rank ? earlier : later;
    endfunction

    value_t lane_key[4], pair_low[2], pair_high[2];
    value_t word_low, word_high, running_low, running_high;
    logic [2:0] valid_pipe;
    tag_t tag_pipe[3];
    logic active;
    logic [1:0] active_head;
    assign low = decode(running_low);
    assign high = decode(running_high);

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            active <= 0;
            valid_pipe <= '0;
            retired_valid <= 0;
        end else if (cancel) begin
            active <= 0;
            valid_pipe <= '0;
            // A range already published under downstream backpressure is stable.
        end else if (start) begin
            active <= 1;
            active_head <= head;
            valid_pipe <= '0;
            retired_valid <= 0;
            running_low <= POS_ZERO;
            running_high <= POS_ZERO;
        end else begin
            valid_pipe <= {valid_pipe[1:0], active && beat_valid};
            if (active && beat_valid) begin
                for (int lane=0;lane<4;lane++)
                    lane_key[lane] <= encode(beat_data[32*lane+:32]);
                tag_pipe[0] <= {beat_head,beat_seq};
            end
            if (valid_pipe[0]) begin
                for (int pair_index=0;pair_index<2;pair_index++) begin
                    pair_low[pair_index] <= smaller(lane_key[2*pair_index],lane_key[2*pair_index+1]);
                    pair_high[pair_index] <= larger(lane_key[2*pair_index],lane_key[2*pair_index+1]);
                end
                tag_pipe[1] <= tag_pipe[0];
            end
            if (valid_pipe[1]) begin
                word_low <= smaller(pair_low[0],pair_low[1]);
                word_high <= larger(pair_high[0],pair_high[1]);
                tag_pipe[2] <= tag_pipe[1];
            end
            if (valid_pipe[2] && tag_pipe[2].head == active_head) begin
                running_low <= smaller(running_low,word_low);
                running_high <= larger(running_high,word_high);
                retired_valid <= 1;
                retired_head <= tag_pipe[2].head;
                retired_seq <= tag_pipe[2].seq;
            end
        end
    end
endmodule
