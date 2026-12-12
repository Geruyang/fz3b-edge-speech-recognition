// Self-contained control connection to the four ordered, elastic SANM FP services.
module sanm_attention_softmax_fp (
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
    output logic done
);
    logic [3:0] fp_req_valid,fp_req_ready,fp_rsp_valid,fp_rsp_ready;
    logic [3:0][3:0] fp_req_op;
    logic [3:0][7:0] fp_req_tag,fp_rsp_tag;
    logic [3:0][31:0] fp_req_a,fp_req_b,fp_rsp_data;

    sanm_attention_softmax control (
        .clk,.rst_n,.cfg_valid,.cfg_ready,.cfg_rows,.cfg_keys,
        .score_valid,.score_ready,.score_data,.prob_valid,.prob_ready,.prob_data,.done,
        .fp_req_valid,.fp_req_ready,.fp_req_op,.fp_req_tag,.fp_req_a,.fp_req_b,
        .fp_rsp_valid,.fp_rsp_ready,.fp_rsp_tag,.fp_rsp_data
    );
    for (genvar lane=0;lane<4;lane++) begin: g_lane
        localparam logic [9:0] OpMask = lane==0 ? 10'h002 : lane==1 ? 10'h020 :
                                        lane==2 ? 10'h001 : 10'h00c;
        logic lane_accept,lane_valid,push,pop,room,occupied;
        logic [7:0] tags[32];
        logic [4:0] head,tail;
        logic [5:0] count;
        assign room = count<6'd32;
        assign occupied = count!=0;
        assign fp_req_ready[lane] = room && lane_accept;
        assign fp_rsp_valid[lane] = occupied && lane_valid;
        assign fp_rsp_tag[lane] = occupied ? tags[head] : 8'b0;
        assign push = fp_req_valid[lane] && fp_req_ready[lane];
        assign pop = fp_rsp_valid[lane] && fp_rsp_ready[lane];
        always_ff @(posedge clk) begin
            if (!rst_n) begin head<='0;tail<='0;count<='0;end
            else begin
                if (push) begin
                    tags[tail]<=fp_req_tag[lane];tail<=tail+1'b1;
                end
                if (pop) head<=head+1'b1;
                unique case ({push,pop})
                    2'b10:count<=count+1'b1;
                    2'b01:count<=count-1'b1;
                    default:count<=count;
                endcase
            end
        end
        sanm_fp_lane #(.OP_MASK(OpMask)) arithmetic (
            .clk,.rst_n,.s_valid(fp_req_valid[lane] && room),.s_ready(lane_accept),
            .s_op(fp_req_op[lane]),.s_a(fp_req_a[lane]),.s_b(fp_req_b[lane]),
            .m_valid(lane_valid),.m_ready(fp_rsp_ready[lane] && occupied),.m_data(fp_rsp_data[lane])
        );
    end
endmodule
