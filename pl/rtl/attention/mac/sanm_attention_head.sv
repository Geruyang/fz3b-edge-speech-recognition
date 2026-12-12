// One I32->FP32 pipeline and one multiply pipeline serve both scores and
// context. Each input reserves its own destination FIFO slot before issue.
module sanm_attention_restore (
    input logic clk, rst_n,
    input logic [31:0] score_scale, value_scale,
    input logic q_valid, output logic q_ready, input logic [31:0] q_int,
    input logic v_valid, output logic v_ready, input logic [31:0] v_int,
    output logic s_valid, input logic s_ready, output logic [31:0] s_float,
    output logic c_valid, input logic c_ready, output logic [31:0] c_float
);
    logic [4:0] reserved[2], queued[2];
    logic [3:0] wr[2], rd[2];
    logic [31:0] data[2][16];
    logic [1:0] request, retire, receive;
    logic choose_v, turn_v, accepted, cast_ready, cast_valid, mul_ready, mul_valid;
    logic [31:0] cast_value, mul_value;
    logic cast_tags[32], mul_tags[32];
    logic [4:0] cast_head, cast_tail, mul_head, mul_tail;
    logic cast_is_v, result_is_v;
    assign request = {v_valid && reserved[1]<16, q_valid && reserved[0]<16};
    assign choose_v = request[1] && (!request[0] || turn_v);
    assign q_ready = rst_n && !choose_v && reserved[0]<16 && cast_ready;
    assign v_ready = rst_n && choose_v && reserved[1]<16 && cast_ready;
    assign accepted = (|request) && cast_ready;
    sanm_fp_lane #(.OP_MASK(10'h040)) cast_i32 (
        .clk,.rst_n,.s_valid(|request),.s_ready(cast_ready),.s_op(4'd6),
        .s_a(choose_v ? v_int : q_int),.s_b(32'b0),
        .m_valid(cast_valid),.m_ready(mul_ready),.m_data(cast_value));
    assign cast_is_v = cast_tags[cast_head];
    sanm_fp_lane #(.OP_MASK(10'h004)) scale (
        .clk,.rst_n,.s_valid(cast_valid),.s_ready(mul_ready),.s_op(4'd2),
        .s_a(cast_value),.s_b(cast_is_v ? value_scale : score_scale),
        .m_valid(mul_valid),.m_ready(1'b1),.m_data(mul_value));
    assign result_is_v = mul_tags[mul_head];
    assign receive = {mul_valid && result_is_v, mul_valid && !result_is_v};
    assign retire = {c_valid && c_ready,s_valid && s_ready};
    assign s_valid = queued[0]!=0;
    assign c_valid = queued[1]!=0;
    assign s_float = data[0][rd[0]];
    assign c_float = data[1][rd[1]];
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            turn_v<=1'b0;
            cast_head<='0; cast_tail<='0; mul_head<='0; mul_tail<='0;
        end else begin
            if (accepted) begin
                turn_v<=!choose_v;
                cast_tags[cast_tail]<=choose_v;
                cast_tail<=cast_tail+1'b1;
            end
            if (cast_valid && mul_ready) begin
                mul_tags[mul_tail]<=cast_is_v;
                cast_head<=cast_head+1'b1;
                mul_tail<=mul_tail+1'b1;
            end
            if (mul_valid) mul_head<=mul_head+1'b1;
        end
    end
    for (genvar k=0; k<2; k++) begin : queue
        logic issued;
        assign issued = accepted && choose_v==1'(k);
        always_ff @(posedge clk) begin
            if (!rst_n) begin
                rd[k]<='0; wr[k]<='0; reserved[k]<='0; queued[k]<='0;
            end else begin
                if (receive[k]) begin data[k][wr[k]]<=mul_value; wr[k]<=wr[k]+1'b1; end
                if (retire[k]) rd[k]<=rd[k]+1'b1;
                unique case ({issued,retire[k]})
                    2'b10: reserved[k]<=reserved[k]+1'b1;
                    2'b01: reserved[k]<=reserved[k]-1'b1;
                    default: ;
                endcase
                unique case ({receive[k],retire[k]})
                    2'b10: queued[k]<=queued[k]+1'b1;
                    2'b01: queued[k]<=queued[k]-1'b1;
                    default: ;
                endcase
            end
        end
    end
endmodule

module sanm_attention_head (
    input logic clk, rst_n,
    input logic cfg_valid, output logic cfg_ready,
    input logic [7:0] cfg_rows, cfg_keys,
    input logic [31:0] cfg_score_scale, cfg_value_scale,
    output logic [9:0] q_addr, k_addr, v_addr,
    input logic [255:0] q_data, k_data, v_data,
    output logic out_valid, input logic out_ready, output logic [127:0] out_data,
    output logic progress
);
    logic active, soft_ready, start, shape_ok;
    logic [7:0] rows, keys;
    logic [31:0] score_scale, value_scale;
    assign shape_ok = cfg_rows!=0 && cfg_rows<=192 && cfg_keys!=0 && cfg_keys<=cfg_rows;
    assign cfg_ready = rst_n && !active && soft_ready && shape_ok;
    assign start = cfg_valid && cfg_ready;

    // Hold the last RAM address on a stalled response. The synchronous RAM
    // therefore keeps the same registered data while the pending tag is held.
    logic q_reading, q_req, q_pending, q_input_ready, q_first, q_last;
    logic [7:0] q_row, q_key;
    logic [1:0] q_group;
    logic [9:0] q_hold, k_hold;
    logic q_dot_valid, q_dot_ready;
    logic [31:0] q_dot;
    assign q_req = q_reading && (!q_pending || q_input_ready);
    assign q_addr = q_req ? {q_row,q_group} : q_hold;
    assign k_addr = q_req ? {q_key,q_group} : k_hold;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            q_reading<=0; q_pending<=0; q_hold<='0; k_hold<='0;
        end else begin
            if (start) begin q_reading<=1; q_row<='0; q_key<='0; q_group<='0; end
            if (!q_pending || q_input_ready) q_pending<=q_req;
            if (q_req) begin
                q_hold<=q_addr; k_hold<=k_addr;
                q_first<=q_group==0; q_last<=q_group==3;
                q_group<=q_group+1'b1;
                if (q_group==3) begin
                    if (q_key==keys-1'b1) begin
                        q_key<='0;
                        if (q_row==rows-1'b1) q_reading<=0;
                        else q_row<=q_row+1'b1;
                    end else q_key<=q_key+1'b1;
                end
            end
        end
    end
    sanm_qk_mac32 #(.TAG_WIDTH(1)) qk (
        .clk,.rst(!rst_n),.in_valid(q_pending),.in_ready(q_input_ready),
        .in_first(q_first),.in_last(q_last),.in_tag(1'b0),.in_q(q_data),.in_k(k_data),
        .out_valid(q_dot_valid),.out_ready(q_dot_ready),.out_tag(),.out_dot(q_dot));

    logic score_valid, score_ready, prob_valid, prob_ready;
    logic [31:0] score;
    logic [15:0] probability;
    sanm_attention_softmax_fp softmax (
        .clk,.rst_n,.cfg_valid(start),.cfg_ready(soft_ready),.cfg_rows,.cfg_keys,
        .score_valid,.score_ready,.score_data(score),
        .prob_valid,.prob_ready,.prob_data(probability),.done());
    // A bank becomes readable only after its final key has been written.
    // Its final V read captures the last probability before bank ownership moves.
    (* ram_style="block" *) logic [15:0] prob_ram [0:511];
    logic [7:0] accepted_rows, filled_rows, pv_row, prob_key, pv_key;
    logic prob_write_valid, prob_write_last;
    logic [8:0] prob_write_addr;
    logic [15:0] prob_write_data;
    logic [1:0] pv_group;
    logic [15:0] pv_prob;
    logic pv_req, pv_pending, pv_first, pv_last, pv_input_ready, pv_vector_valid, pv_vector_ready;
    logic [9:0] v_hold;
    logic [1023:0] pv_vector;
    assign prob_ready = active && (accepted_rows-pv_row)<8'd2;
    assign pv_req = active && pv_row<filled_rows && (!pv_pending || pv_input_ready);
    assign v_addr = pv_req ? {pv_key,pv_group} : v_hold;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            accepted_rows<='0; filled_rows<='0; pv_row<='0; pv_pending<=0; v_hold<='0;
            prob_write_valid<=0;
        end else begin
            if (start) begin
                accepted_rows<='0; filled_rows<='0; pv_row<='0; prob_key<='0; pv_key<='0; pv_group<='0;
            end
            prob_write_valid<=prob_valid && prob_ready;
            if (prob_valid && prob_ready) begin
                prob_write_addr<={accepted_rows[0],prob_key};
                prob_write_data<=probability;
                prob_write_last<=prob_key==keys-1'b1;
                if (prob_key==keys-1'b1) begin prob_key<='0; accepted_rows<=accepted_rows+1'b1; end
                else prob_key<=prob_key+1'b1;
            end
            if (prob_write_valid) begin
                prob_ram[prob_write_addr]<=prob_write_data;
                if (prob_write_last) filled_rows<=filled_rows+1'b1;
            end
            if (!pv_pending || pv_input_ready) pv_pending<=pv_req;
            if (pv_req) begin
                v_hold<=v_addr;
                pv_prob<=prob_ram[{pv_row[0],pv_key}];
                pv_first<=pv_key==0; pv_last<=pv_key==keys-1'b1;
                if (pv_key==keys-1'b1) begin
                    pv_key<='0;
                    pv_group<=pv_group+1'b1;
                    if (pv_group==3) pv_row<=pv_row+1'b1;
                end else pv_key<=pv_key+1'b1;
            end
        end
    end
    // A completed PV result no longer holds 32 DSPs while restore
    // serializes it. Lane zero can leave on the arrival edge. If restore
    // stalls the same value is kept in the snapshot until accepted.
    logic pv_complete, snapshot_valid;
    logic [1023:0] pv_sums;
    sanm_pv_mac32 #(.TAG_WIDTH(1)) pv (
        .clk,.rst(!rst_n),.in_valid(pv_pending),.in_ready(pv_input_ready),
        .in_first(pv_first),.in_last(pv_last),.in_tag(1'b0),.in_probability(pv_prob),.in_v(v_data),
        .out_valid(pv_complete),.out_ready(!snapshot_valid),.out_tag(),.out_sums(pv_sums));
    assign pv_vector_valid = snapshot_valid || pv_complete;
    always_ff @(posedge clk) begin
        if (!rst_n || start) snapshot_valid <= 1'b0;
        else if (!snapshot_valid && pv_complete) snapshot_valid <= 1'b1;
        else if (pv_vector_ready) snapshot_valid <= 1'b0;
        if (pv_complete && !snapshot_valid) pv_vector <= pv_sums;
    end

    logic [4:0] lane;
    logic scalar_in_ready, scalar_out_valid, scalar_out_ready;
    logic [31:0] scalar;
    assign pv_vector_ready = scalar_in_ready && lane==31;
    always_ff @(posedge clk) begin
        if (!rst_n || start) lane<='0;
        else if (pv_vector_valid && scalar_in_ready) lane<=lane+1'b1;
    end
    sanm_attention_restore restore (
        .clk,.rst_n,.score_scale,.value_scale,.q_valid(q_dot_valid),.q_ready(q_dot_ready),.q_int(q_dot),
        .v_valid(pv_vector_valid),.v_ready(scalar_in_ready),.v_int(snapshot_valid ? pv_vector[lane*32+:32] : pv_sums[31:0]),
        .s_valid(score_valid),.s_ready(score_ready),.s_float(score),
        .c_valid(scalar_out_valid),.c_ready(scalar_out_ready),.c_float(scalar));

    logic [1:0] word_lane;
    logic [4:0] write_word;
    logic [7:0] write_row;
    assign scalar_out_ready = !out_valid || out_ready;
    assign progress = (q_pending && q_input_ready) || (q_dot_valid && q_dot_ready) ||
                      (score_valid && score_ready) || (prob_valid && prob_ready) ||
                      (pv_pending && pv_input_ready) || (pv_vector_valid && scalar_in_ready) ||
                      (scalar_out_valid && scalar_out_ready) || (out_valid && out_ready);
    always_ff @(posedge clk) begin
        if (!rst_n) begin active<=0; out_valid<=0; word_lane<='0; end
        else begin
            if (start) begin
                active<=1; rows<=cfg_rows; keys<=cfg_keys;
                score_scale<=cfg_score_scale; value_scale<=cfg_value_scale;
                write_row<='0; write_word<='0; word_lane<='0;
            end
            if (out_valid && out_ready) begin
                out_valid<=0; write_word<=write_word+1'b1;
                if (write_word==31) begin
                    write_row<=write_row+1'b1;
                    if (write_row==rows-1'b1) active<=0;
                end
            end
            if (scalar_out_valid && scalar_out_ready) begin
                out_data[word_lane*32+:32]<=scalar;
                word_lane<=word_lane+1'b1;
                if (word_lane==3) out_valid<=1;
            end
        end
    end
endmodule
