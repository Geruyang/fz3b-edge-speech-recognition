// One attention head. FP service lanes preserve accepted request order and tags.
module sanm_attention_softmax (
    input  logic clk, rst_n,
    input  logic cfg_valid,
    output logic cfg_ready,
    input  logic [7:0] cfg_rows, cfg_keys,
    input  logic score_valid,
    output logic score_ready,
    input  logic [31:0] score_data,
    output logic prob_valid,
    input  logic prob_ready,
    output logic [15:0] prob_data,
    output logic done,
    output logic [3:0] fp_req_valid,
    input  logic [3:0] fp_req_ready,
    output logic [3:0][3:0] fp_req_op,
    output logic [3:0][7:0] fp_req_tag,
    output logic [3:0][31:0] fp_req_a, fp_req_b,
    input  logic [3:0] fp_rsp_valid,
    output logic [3:0] fp_rsp_ready,
    input  logic [3:0][7:0] fp_rsp_tag,
    input  logic [3:0][31:0] fp_rsp_data
);
    localparam logic [3:0] Add=0, Sub=1, Mul=2, Div=3, Exp=5;
    typedef enum logic [1:0] {Idle, MapExp, Tree, Factor} phase_t;
    phase_t phase;
    logic active, factor_sent;
    logic [7:0] rows, keys, collected, normalized, emitted;
    logic [7:0] collect_key, sub_issue, accumulated, mul_issue, mul_retire;
    logic [3:0] tree_pairs, tree_issue, tree_retire;
    logic [15:0] sum_busy;
    logic [31:0] peak, row_peak[2], factors[2], sums[16];
    (* ram_style = "distributed" *) logic [31:0] raw [0:511];
    (* ram_style = "distributed" *) logic [31:0] exp_value [0:511];
    logic [8:0] raw_read_address, exp_read_address;
    logic sub_fire, sum_fire, scale_fire, sum_reply, scale_reply;
    logic issue_mul, div_port;

    // The incumbent finite-value comparator selects its second operand on ties.
    function automatic logic [31:0] ordered(input logic [31:0] a);
        if (a[30:0]=='0) return 32'h80000000;
        return a[31] ? ~a : (a ^ 32'h80000000);
    endfunction

    // Exact nonnegative binary32 -> Q15 code RNE for the mathematical domain [0,32768].
    function automatic logic [15:0] round_code(input logic [30:0] a);
        logic [23:0] sig, half_ulp, rem_bits;
        logic [15:0] whole;
        logic [4:0] shift;
        sig = {1'b1,a[22:0]};
        if (a[30:23]<126) return '0;
        if (a[30:23]>142) return '0; // matches low 16 bits of bounded conversion
        shift = 5'd22 - a[27:23]; // (150 - biased exponent) modulo 32, here 8..24
        whole = 16'(sig >> shift);
        half_ulp = 24'd1 << (shift-1'b1);
        rem_bits = sig & ((half_ulp<<1)-1'b1);
        return whole[15:0]+{15'd0,(rem_bits>half_ulp || (rem_bits==half_ulp && whole[0]))};
    endfunction

    assign cfg_ready = rst_n && !active && cfg_keys!=0 && cfg_keys<=cfg_rows && cfg_rows<=192;
    assign score_ready = active && collected<rows && (collected-emitted)<8'd2;
    assign issue_mul = active && emitted<normalized && mul_issue<keys;
    assign div_port = phase==Factor && !factor_sent && !issue_mul;
    assign sub_fire = fp_req_valid[0] && fp_req_ready[0];
    assign sum_fire = fp_req_valid[2] && fp_req_ready[2];
    assign scale_fire = fp_req_valid[3] && fp_req_ready[3];
    assign sum_reply = fp_rsp_valid[2] && fp_rsp_ready[2];
    assign scale_reply = fp_rsp_valid[3] && fp_rsp_ready[3];

    assign fp_req_valid[0] = phase==MapExp && sub_issue<keys;
    assign fp_req_tag[0] = sub_issue;
    assign fp_req_op[0] = Sub;
    assign raw_read_address = {normalized[0], sub_issue<8'd192 ? sub_issue : 8'd0};
    assign fp_req_a[0] = raw[raw_read_address];
    assign fp_req_b[0] = row_peak[normalized[0]];

    assign fp_req_valid[1] = phase==MapExp && fp_rsp_valid[0];
    assign fp_req_tag[1] = fp_rsp_tag[0];
    assign fp_req_op[1] = Exp;
    assign fp_req_a[1] = fp_rsp_data[0];
    assign fp_req_b[1] = '0;
    assign fp_rsp_ready[0] = phase==MapExp && fp_req_ready[1];

    assign fp_req_valid[2] = (phase==Tree && tree_issue<tree_pairs) ||
        (phase==MapExp && fp_rsp_valid[1] && !sum_busy[fp_rsp_tag[1][3:0]]);
    assign fp_req_tag[2] = phase==Tree ? {4'b0,tree_issue} : fp_rsp_tag[1];
    assign fp_req_op[2] = Add;
    assign fp_req_a[2] = phase==Tree ? sums[{tree_issue[2:0],1'b0}] : sums[fp_rsp_tag[1][3:0]];
    assign fp_req_b[2] = phase==Tree ? sums[{tree_issue[2:0],1'b1}] : fp_rsp_data[1];
    assign fp_rsp_ready[1] = phase==MapExp && fp_req_ready[2] && !sum_busy[fp_rsp_tag[1][3:0]];
    assign fp_rsp_ready[2] = phase==MapExp || phase==Tree;

    assign fp_req_valid[3] = div_port || issue_mul;
    assign fp_req_tag[3] = div_port ? 8'hff : mul_issue;
    assign fp_req_op[3] = div_port ? Div : Mul;
    assign exp_read_address = {emitted[0], mul_issue<8'd192 ? mul_issue : 8'd0};
    assign fp_req_a[3] = div_port ? 32'h47000000 : exp_value[exp_read_address];
    assign fp_req_b[3] = div_port ? sums[0] : factors[emitted[0]];
    assign fp_rsp_ready[3] = fp_rsp_tag[3]==8'hff ? (phase==Factor && factor_sent) :
                                                     (active && emitted<normalized && prob_ready);
    assign prob_valid = active && emitted<normalized && fp_rsp_valid[3] && fp_rsp_tag[3]!=8'hff;
    assign prob_data = round_code(fp_rsp_data[3][30:0]);

    // A row occupies 192 of the 256 words selected by each bank bit.
    always_ff @(posedge clk) begin
        if (rst_n && score_valid && score_ready)
            raw[{collected[0], collect_key}] <= score_data;
    end

    always_ff @(posedge clk) begin
        if (rst_n && phase==MapExp && sum_fire)
            exp_value[{normalized[0], fp_req_tag[2]}] <= fp_req_b[2];
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            active<=0; done<=0; phase<=Idle; factor_sent<=0;
            rows<='0; keys<='0; collected<='0; normalized<='0; emitted<='0;
            collect_key<='0; sub_issue<='0; accumulated<='0; sum_busy<='0;
            mul_issue<='0; mul_retire<='0; tree_issue<='0; tree_retire<='0; tree_pairs<='0;
            peak<='0;
        end else begin
            done<=0;
            if (cfg_valid && cfg_ready) begin
                active<=1; rows<=cfg_rows; keys<=cfg_keys;
                collected<='0; normalized<='0; emitted<='0; collect_key<='0;
                mul_issue<='0; mul_retire<='0;
            end
            if (score_valid && score_ready) begin
                if (collect_key==0 || ordered(peak)<=ordered(score_data)) peak<=score_data;
                if (collect_key+1'b1==keys) begin
                    row_peak[collected[0]]<=(collect_key!=0 && ordered(peak)>ordered(score_data)) ? peak : score_data;
                    collected<=collected+1'b1; collect_key<='0;
                end else collect_key<=collect_key+1'b1;
            end
            if (scale_fire && !div_port) mul_issue<=mul_issue+1'b1;
            if (prob_valid && prob_ready) begin
                if (mul_retire+1'b1==keys) begin
                    mul_retire<='0; mul_issue<='0; emitted<=emitted+1'b1;
                    if (emitted+1'b1==rows) begin active<=0; done<=1; end
                end else mul_retire<=mul_retire+1'b1;
            end
            unique case (phase)
                Idle: if (active && normalized<collected) begin
                    sub_issue<='0; accumulated<='0; sum_busy<='0;
                    for (int i=0;i<16;i++) sums[i]<='0;
                    phase<=MapExp;
                end
                MapExp: begin
                    if (sub_fire) sub_issue<=sub_issue+1'b1;
                    if (sum_fire) begin
                        sum_busy[fp_req_tag[2][3:0]]<=1'b1;
                    end
                    if (sum_reply) begin
                        sums[fp_rsp_tag[2][3:0]]<=fp_rsp_data[2];
                        sum_busy[fp_rsp_tag[2][3:0]]<=1'b0;
                        accumulated<=accumulated+1'b1;
                        if (accumulated+1'b1==keys) begin
                            tree_pairs<=8; tree_issue<='0; tree_retire<='0; phase<=Tree;
                        end
                    end
                end
                Tree: begin
                    if (sum_fire) tree_issue<=tree_issue+1'b1;
                    if (sum_reply) begin
                        sums[fp_rsp_tag[2][3:0]]<=fp_rsp_data[2];
                        tree_retire<=tree_retire+1'b1;
                        if (tree_retire+1'b1==tree_pairs) begin
                            tree_issue<='0; tree_retire<='0; tree_pairs<=tree_pairs>>1;
                            if (tree_pairs==1) begin factor_sent<=0; phase<=Factor; end
                        end
                    end
                end
                Factor: begin
                    if (scale_fire && div_port) factor_sent<=1;
                    if (scale_reply && fp_rsp_tag[3]==8'hff) begin
                        factors[normalized[0]]<=fp_rsp_data[3];
                        normalized<=normalized+1'b1; phase<=Idle;
                    end
                end
                default: phase<=Idle;
            endcase
        end
    end
endmodule
