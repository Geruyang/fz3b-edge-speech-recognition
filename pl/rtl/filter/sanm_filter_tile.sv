// One 16-column depthwise FSMN tile. Input is row-major, issue/output is column-major.
// The loader and evaluator independently own successive banks until done is accepted.
module sanm_filter_tile #(
    parameter int unsigned MACS = 3,
    parameter bit GUARD_STORAGE = 0
) (
    input logic clk, rst_n,
    input logic cfg_valid, output logic cfg_ready,
    input logic [7:0] cfg_rows, cfg_valid_rows, input logic [8:0] cfg_first_col,
    input logic v_valid, output logic v_ready, input logic [511:0] v_data,
    input logic w_valid, output logic w_ready, input logic [31:0] w_data,
    output logic out_valid, input logic out_ready, output logic [31:0] out_data,
    output logic [7:0] out_row, output logic [8:0] out_col,
    output logic done_valid, input logic done_ready, output logic done_error, output logic progress,
    output logic fp_s_valid, input logic fp_s_ready, output logic [3:0] fp_s_op,
    output logic [31:0] fp_s_a, fp_s_b, input logic fp_m_valid,
    output logic fp_m_ready, input logic [31:0] fp_m_data
);
    localparam logic [31:0] ONE = 32'h3f800000, LIMIT = 32'h42fe0000;
    localparam int GROUPS = (11 + MACS - 1) / MACS;
    typedef enum logic [4:0] {IDLE, START_LANE, SS, WS, INV_S, INV_W, SCALE,
        TAP_BATCH, WAVE_BATCH, WARM, DOT_BATCH, SCALE_BATCH, ADD_BATCH, PAD_ROWS, DONE} state_t;
    state_t state;
    logic [1:0] produced, consumed;
    wire fill_bank = produced[0];
    wire run_bank = consumed[0];
    logic filling, bad[2];
    logic [7:0] rows[2], valid_rows[2], load_row, load_weight;
    logic [8:0] first_col[2];
    logic [3:0] load_lane, load_tap, lane;
    localparam integer PHASE_BITS=GROUPS>1 ? $clog2(GROUPS) : 1;
    logic [PHASE_BITS-1:0] phase;
    logic [7:0] time_index, fetch_index, retire_index;
    logic slot_valid, prefetch, batch_issue, batch_reply;
    logic [30:0] vmax[2][16];
    (* ram_style="distributed" *) logic [30:0] weight_max[32];
    logic [30:0] tap_max, selected_max;
    logic [4:0] completed_channel;
    logic commit_max;
    logic [31:0] sample_value, weight_read;
    logic row_ready, drained;
    logic row_open, sample_read;

    assign sample_read=prefetch && (state==WAVE_BATCH || state==ADD_BATCH);
    if (GUARD_STORAGE) begin : physical_signal
        sanm_filter_guard_samples storage (.clk,.rst_n,.row_valid(v_valid && row_open),
            .row_ready,.row_bank(fill_bank),.row_index(load_row),.row_padding(load_row>=valid_rows[fill_bank]),
            .row_data(v_data),.drained,.rd_en(sample_read),.rd_bank(run_bank),
            .rd_row(fetch_index),.rd_lane(lane),.rd_data(sample_value));
    end else begin : wide_signal
        logic [31:0] v_read[16];
        assign row_ready=1;
        assign drained=1;
        assign sample_value=v_read[lane];
        // 2 x 256 row addresses per independent lane; at most 192 rows are written.
        for (genvar i=0; i<16; ++i) begin : samples
            (* ram_style="block" *) logic [31:0] bank[512];
            always_ff @(posedge clk) begin
                if (v_valid && v_ready)
                    bank[{fill_bank,load_row}] <= load_row < valid_rows[fill_bank] ? v_data[32*i +: 32] : 32'b0;
                if (sample_read) v_read[i] <= bank[{run_bank,fetch_index}];
            end
        end
    end
    (* ram_style="block" *) logic [31:0] weights[512];
    wire [7:0] weight_index = 8'(lane * 11 + fetch_index[3:0]);
    always_ff @(posedge clk) begin
        if (w_valid && w_ready) weights[{fill_bank,load_weight}] <= w_data;
        if (prefetch && state==TAP_BATCH) weight_read <= weights[{run_bank,weight_index}];
    end

    // Two slots are full when positions match but the wrap bits differ.
    wire banks_full = (produced[0] == consumed[0]) && (produced[1] != consumed[1]);
    assign cfg_ready = !filling && !banks_full;
    assign v_ready = row_open && row_ready;
    assign w_ready = filling && load_weight < 176;
    // The parameter port supplies 16 ordered groups of eleven FP32 words.
    // Advance only on acceptance. The first word overwrites any prior peak.
    // The delayed write copies the registered maximum after tap 10, while
    // the next group can accept tap 0. The consumer first enters IDLE then
    // START_LANE, so even the last channel commits before its first use.
    always_ff @(posedge clk) begin
        commit_max <= rst_n && w_valid && w_ready && load_tap == 10;
        if (w_valid && w_ready) begin
            if (load_tap == 0 || w_data[30:0] > tap_max)
                tap_max <= w_data[30:0];
            completed_channel <= {fill_bank,load_lane};
        end
        if (rst_n && commit_max) weight_max[completed_channel] <= tap_max;
        if (state == START_LANE) selected_max <= weight_max[{run_bank,lane}];
    end

    wire cfg_bad = cfg_rows==0 || cfg_rows>192 || cfg_valid_rows==0 || cfg_valid_rows>cfg_rows || cfg_first_col[3:0]!=0;
    // Cache current-bank permission locally. Do not use RAM read data
    // followed by an 8-bit comparison in the upstream ready path.
    logic [7:0] last_line;
    always_ff @(posedge clk) begin
        if (!rst_n) row_open <= 1'b0;
        else if (cfg_valid && cfg_ready) begin
            row_open <= !cfg_bad;
            last_line <= cfg_rows - 1'b1;
        end else if (v_valid && v_ready && load_row == last_line)
            row_open <= 1'b0;
    end
    wire v_finished = (load_row==rows[fill_bank] && drained) ||
                      (!GUARD_STORAGE && v_valid && v_ready && load_row+1'b1==rows[fill_bank]);
    wire w_finished = load_weight==176 || (w_valid && w_ready && load_weight==175);
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            filling <= 0;
            produced <= 0;
        end else if (cfg_valid && cfg_ready) begin
            rows[fill_bank] <= cfg_rows;
            valid_rows[fill_bank] <= cfg_valid_rows;
            first_col[fill_bank] <= cfg_first_col;
            bad[fill_bank] <= cfg_bad;
            filling <= !cfg_bad;
            if (cfg_bad) produced <= produced+1'b1;
            load_row<=0; load_weight<=0; load_lane<=0; load_tap<=0;
            for (int i=0;i<16;++i) vmax[fill_bank][i]<=0;
        end else if (filling) begin
            if (v_valid && v_ready) begin
                load_row <= load_row+1'b1;
                for (int i=0;i<16;++i)
                    if (load_row<valid_rows[fill_bank] && v_data[32*i +: 31]>vmax[fill_bank][i])
                        vmax[fill_bank][i] <= v_data[32*i +: 31];
            end
            if (w_valid && w_ready) begin
                load_weight <= load_weight+1'b1;
                if (load_tap==10) begin load_tap<=0; load_lane<=load_lane+1'b1; end
                else load_tap<=load_tap+1'b1;
            end
            if (v_finished && w_finished) begin filling<=0; produced<=produced+1'b1; end
        end
    end

    // Round binary32 to nearest even, saturating to the signed symmetric code.
    function automatic logic signed [7:0] code8(input logic [31:0] bits);
        logic [23:0] mant;
        logic [7:0] whole;
        logic [24:0] half_bit, remainder;
        logic [4:0] shift;
        logic [7:0] magnitude;
        mant={1'b1,bits[22:0]};
        shift=5'(150-bits[30:23]);
        half_bit=25'd1<<(shift-1'b1);
        whole=8'(mant>>shift);
        remainder={1'b0,mant}&((half_bit<<1)-1'b1);
        if (bits[30:23]<126) magnitude=0;
        else if (bits[30:23]>=134) magnitude=127;
        else begin
            magnitude=whole+8'(remainder>half_bit || (remainder==half_bit && whole[0]));
            if (magnitude>127) magnitude=127;
        end
        return bits[31] ? -$signed(magnitude) : $signed(magnitude);
    endfunction

    // Input and output row tags are implicit monotonic sequence numbers. Only one
    // column and one type of batched operation is live at a time. Shared FP may
    // accept many rows before retiring the oldest, and always returns in order.
    logic signed [7:0] coeff[11], window[11];
    (* ram_style="distributed" *) logic signed [7:0] codes[256];
    (* ram_style="block" *) logic [31:0] temporary[256];
    logic [31:0] read_value;
    logic [31:0] ss, ws, inv_s, inv_w, scale;
    logic scalar_sent, need_shift, dots_sent, fetched_valid_row;
    // Symmetric codes are bounded by 127; one product is at most 16,129.
    // At the default three taps per phase, the phase and complete sums fit 17 and 19 bits.
    localparam integer ACTIVE_TAPS=MACS<11 ? MACS : 11;
    localparam integer SUM_BITS=1+$clog2(ACTIVE_TAPS*16129+1);
    localparam integer LEAVES=1<<$clog2(ACTIVE_TAPS);
    logic signed [18:0] dot, queued_dot, next_dot;
    logic signed [SUM_BITS-1:0] tree[1:2*LEAVES-1];
    logic queued, queued_last, last_admitted, queue_put;
    logic [7:0] batch_length, pad_row;
    logic fetched_stage, scalar_stage, last_phase;
    assign scalar_stage=state==SS || state==WS || state==INV_S || state==INV_W || state==SCALE;
    assign fetched_stage=state==TAP_BATCH || state==WAVE_BATCH || state==SCALE_BATCH || state==ADD_BATCH;
    assign batch_length=state==TAP_BATCH ? 8'd11 :
                        state==WAVE_BATCH ? rows[run_bank]+8'd5 : valid_rows[run_bank];
    // One registered address read, elastic under request backpressure.
    assign prefetch=fetched_stage && fetch_index<batch_length && (!slot_valid || fp_s_ready);
    assign last_phase=phase==PHASE_BITS'(GROUPS-1);
    assign queue_put=state==DOT_BATCH && pipe_valid[4] && pipe_ready;
    assign batch_issue=fp_s_valid && fp_s_ready;
    assign batch_reply=fp_m_valid && fp_m_ready;
    always_ff @(posedge clk) begin
        if (batch_reply && state==WAVE_BATCH) codes[retire_index]<=code8(fp_m_data);
        if (batch_reply && (state==DOT_BATCH || state==SCALE_BATCH))
            temporary[retire_index]<=fp_m_data;
        if (prefetch && (state==SCALE_BATCH || state==ADD_BATCH)) read_value<=temporary[fetch_index];
    end

    // Move the time window when accepting a new output row. Padding beyond
    // the physical input was already generated during sample quantization.
    logic [4:0] pipe_valid, pipe_last;
    logic signed [15:0] products [11];
    logic signed [16:0] sum2 [6];
    logic signed [17:0] sum4 [3];
    logic signed [18:0] sum8 [2], sum11;
    logic pipe_ready, launch;
    assign pipe_ready=!pipe_valid[4] || !queued || fp_s_ready;
    assign launch=state==DOT_BATCH && !dots_sent && pipe_ready;
    always_ff @(posedge clk) begin
        if (!rst_n || state!=DOT_BATCH) begin
            pipe_valid<='0;
            pipe_last<='0;
        end else if(pipe_ready) begin
            pipe_valid<={pipe_valid[3:0], launch};
            pipe_last<={pipe_last[3:0], launch && (time_index==valid_rows[run_bank]+8'd4)};
            if(launch) begin
                for(int k=0;k<10;k++) products[k]<=window[k+1]*coeff[k];
                products[10]<=codes[time_index]*coeff[10];
            end
            if(pipe_valid[0]) begin
                for(int k=0;k<5;k++) sum2[k]<=17'(products[k*2])+17'(products[k*2+1]);
                sum2[5]<=17'(products[10]);
            end
            if(pipe_valid[1])
                for(int k=0;k<3;k++) sum4[k]<=18'(sum2[k*2])+18'(sum2[k*2+1]);
            if(pipe_valid[2]) begin
                sum8[0]<=19'(sum4[0])+19'(sum4[1]);
                sum8[1]<=19'(sum4[2]);
            end
            if(pipe_valid[3]) sum11<=sum8[0]+sum8[1];
        end
    end
    assign out_valid=(state==ADD_BATCH && fp_m_valid) || state==PAD_ROWS;
    assign out_row=state==PAD_ROWS ? pad_row : retire_index;
    assign out_col=first_col[run_bank]+9'(lane);
    assign out_data=state==PAD_ROWS ? 32'b0 : fp_m_data;
    assign done_valid=state==DONE;
    assign done_error=bad[run_bank];
    assign progress=batch_reply || state==WARM ||
                    (launch || queue_put) ||
                    (state==PAD_ROWS && out_ready);
    always_comb begin
        fp_s_valid=0; fp_s_op=0; fp_s_a=0; fp_s_b=0;
        if (scalar_stage) fp_s_valid=!scalar_sent;
        else if (fetched_stage) fp_s_valid=slot_valid;
        else if (state==DOT_BATCH) fp_s_valid=queued;
        unique case (state)
            SS: begin fp_s_op=3; fp_s_a={1'b0,vmax[run_bank][lane]}; fp_s_b=LIMIT; end
            WS: begin fp_s_op=3; fp_s_a={1'b0,selected_max}; fp_s_b=LIMIT; end
            INV_S: begin fp_s_op=3; fp_s_a=ONE; fp_s_b=ss; end
            INV_W: begin fp_s_op=3; fp_s_a=ONE; fp_s_b=ws; end
            SCALE: begin fp_s_op=2; fp_s_a=ss; fp_s_b=ws; end
            TAP_BATCH: begin fp_s_op=2; fp_s_a=weight_read; fp_s_b=inv_w; end
            WAVE_BATCH: begin fp_s_op=2; fp_s_a=fetched_valid_row ? sample_value : 32'b0; fp_s_b=inv_s; end
            DOT_BATCH: begin fp_s_op=6; fp_s_a=32'($signed(queued_dot)); end
            SCALE_BATCH: begin fp_s_op=2; fp_s_a=read_value; fp_s_b=scale; end
            ADD_BATCH: begin fp_s_op=0; fp_s_a=read_value; fp_s_b=sample_value; end
            default: ;
        endcase
        fp_m_ready=(scalar_stage && scalar_sent) || state==TAP_BATCH || state==WAVE_BATCH ||
                   state==DOT_BATCH || state==SCALE_BATCH || (state==ADD_BATCH && out_ready);
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state<=IDLE; consumed<=0; scalar_sent<=0; slot_valid<=0;
            fetch_index<=0; retire_index<=0;
            queued<=0; queued_last<=0; last_admitted<=0;
        end else begin
            if (scalar_stage && batch_issue) scalar_sent<=1;
            if (scalar_stage && batch_reply) scalar_sent<=0;
            if (prefetch) begin
                slot_valid<=1;
                fetched_valid_row<=fetch_index<valid_rows[run_bank];
                fetch_index<=fetch_index+1'b1;
            end else if (fetched_stage && batch_issue) slot_valid<=0;
            if ((fetched_stage || state==DOT_BATCH) && batch_reply) begin
                retire_index<=retire_index+1'b1;
                // Finish a phase only after its last response, including under stalls.
                if (retire_index+1'b1==batch_length) begin
                    retire_index<=0; fetch_index<=0; slot_valid<=0;
                end
            end
            unique case (state)
                IDLE: if (produced!=consumed) begin lane<=0; state<=bad[run_bank]?DONE:START_LANE; end
                START_LANE: begin
                    for (int k=0;k<11;++k) window[k]<=0;
                    fetch_index<=0; retire_index<=0; slot_valid<=0; state<=SS;
                end
                SS: if (batch_reply) begin ss<=vmax[run_bank][lane]==0 ? ONE:fp_m_data; state<=WS; end
                WS: if (batch_reply) begin ws<=selected_max==0 ? ONE:fp_m_data; state<=INV_S; end
                INV_S: if (batch_reply) begin inv_s<=fp_m_data; state<=INV_W; end
                INV_W: if (batch_reply) begin inv_w<=fp_m_data; state<=SCALE; end
                SCALE: if (batch_reply) begin scale<=fp_m_data; state<=TAP_BATCH; end
                TAP_BATCH: if (batch_reply) begin
                    coeff[retire_index[3:0]]<=code8(fp_m_data);
                    if (retire_index==10) state<=WAVE_BATCH;
                end
                WAVE_BATCH: if (batch_reply && retire_index+1'b1==batch_length) begin
                    time_index<=0; state<=WARM; last_admitted<=0;
                end
                WARM: begin
                    for (int k=0;k<10;++k) window[k]<=window[k+1];
                    window[10]<=codes[time_index];
                    time_index<=time_index+1'b1;
                    if (time_index==4) begin state<=DOT_BATCH; need_shift<=1; dots_sent<=0; end
                end
                DOT_BATCH: begin
                    if (batch_issue) begin
                        queued<=0;
                        if (queued_last) last_admitted<=1;
                    end
                    if(queue_put) begin
                        queued<=1; queued_dot<=sum11; queued_last<=pipe_last[4];
                    end
                    if(launch) begin
                        for(int k=0;k<10;k++) window[k]<=window[k+1];
                        window[10]<=codes[time_index];
                        if(time_index==valid_rows[run_bank]+8'd4) dots_sent<=1;
                        else time_index<=time_index+1'b1;
                    end
                    if (batch_reply && last_admitted && retire_index+1'b1==valid_rows[run_bank]) state<=SCALE_BATCH;
                end
                SCALE_BATCH: if (batch_reply && retire_index+1'b1==batch_length) state<=ADD_BATCH;
                ADD_BATCH: if (batch_reply && retire_index+1'b1==batch_length) begin
                    if (valid_rows[run_bank]<rows[run_bank]) begin pad_row<=valid_rows[run_bank]; state<=PAD_ROWS; end
                    else if (lane==15) state<=DONE;
                    else begin lane<=lane+1'b1; state<=START_LANE; end
                end
                PAD_ROWS: if (out_ready) begin
                    if (pad_row+1'b1!=rows[run_bank]) pad_row<=pad_row+1'b1;
                    else if (lane==15) state<=DONE;
                    else begin lane<=lane+1'b1; state<=START_LANE; end
                end
                DONE: if (done_ready) begin consumed<=consumed+1'b1; state<=IDLE; end
                default: state<=IDLE;
            endcase
        end
    end
endmodule
