// Ready/valid binary32 service. OP_MASK removes unused operators at elaboration.
// Mixed fast and iterative requests may coexist; replies retire in issue order.
module sanm_fp_lane #(
    parameter logic [9:0] OP_MASK = 10'h3ff,
    parameter int ORDER_LOG2 = 4
) (
    input logic clk, rst_n,
    input logic s_valid, output logic s_ready,
    input logic [3:0] s_op,
    input logic [31:0] s_a, s_b,
    output logic m_valid, input logic m_ready, output logic [31:0] m_data
);
    localparam logic [2:0] PIPE_MASK = OP_MASK[2:0];
    localparam logic [2:0] SLOW_MASK = {OP_MASK[8],OP_MASK[4],OP_MASK[3]};
    localparam logic [2:0] CAST_MASK = {OP_MASK[9],OP_MASK[7],OP_MASK[6]};
    localparam logic [3:0] USED = {(|CAST_MASK),OP_MASK[5],(|SLOW_MASK),(|PIPE_MASK)};
    localparam int ACTIVE = $countones(USED);
    logic [1:0] source, head;
    logic enabled, space, has_head;
    logic [3:0] i_valid, i_ready, o_valid, o_ready;
    logic [31:0] o_data[4];

    always_comb begin
        unique case (s_op)
            0,1,2: source=2'd0;
            3,4,8: source=2'd1;
            5:     source=2'd2;
            default: source=2'd3;
        endcase
        enabled = s_op <= 9 && OP_MASK[s_op];
    end
    assign s_ready = rst_n && enabled && space && i_ready[source];
    for (genvar k=0;k<4;k++) begin : g_handshake
        assign i_valid[k] = rst_n && s_valid && enabled && space && source==k;
        assign o_ready[k] = rst_n && m_ready && has_head && head==k;
    end
    assign m_valid = rst_n && has_head && o_valid[head];
    assign m_data = o_data[head];

    if (ACTIVE <= 1) begin : g_single
        assign head = USED[0] ? 2'd0 : USED[1] ? 2'd1 : USED[2] ? 2'd2 : 2'd3;
        assign has_head = ACTIVE != 0;
        assign space = 1'b1;
    end else begin : g_order
        // A small tag FIFO permits fast-pipe results to wait behind a divide.
        localparam int DEPTH = 1 << ORDER_LOG2;
        logic [1:0] tags[DEPTH];
        logic [ORDER_LOG2-1:0] next_read_ptr, write_ptr;
        logic [ORDER_LOG2:0] count;
        logic push, pop;
        assign space = !count[ORDER_LOG2];
        assign has_head = count != 0;
        assign push = s_valid && s_ready;
        assign pop = m_valid && m_ready;
        always_ff @(posedge clk) begin
            if (!rst_n) begin
                next_read_ptr <= ORDER_LOG2'(1);
                head <= '0;
                write_ptr <= '0;
                count <= '0;
            end else begin
                if (push) begin
                    tags[write_ptr] <= source;
                    write_ptr <= write_ptr+1'b1;
                end
                // When the head retires, load its successor from the table. If
                // the queue was empty or its sole head is being replaced, the
                // successor is the accepted request on this very edge.
                if (push && (count == 0 || (count == 1 && pop)))
                    head <= source;
                else if (pop && count > 1)
                    head <= tags[next_read_ptr];
                if (pop) next_read_ptr <= next_read_ptr+1'b1;
                unique case ({push,pop})
                    2'b10: count <= count+1'b1;
                    2'b01: count <= count-1'b1;
                    default: ;
                endcase
            end
        end
    end

    if (USED[0]) begin : g_pipe
        sanm_fp_pipe #(.OP_MASK(PIPE_MASK)) u_pipe (
            .clk, .rst_n, .s_valid(i_valid[0]),.s_ready(i_ready[0]),.s_op(s_op[1:0]),.s_a,.s_b,
            .m_valid(o_valid[0]),.m_ready(o_ready[0]),.m_data(o_data[0]));
    end
    if (USED[1]) begin : g_slow
        sanm_fp_slow #(.OP_MASK(SLOW_MASK)) u_slow (
            .clk, .rst_n, .s_valid(i_valid[1]),.s_ready(i_ready[1]),.s_op,.s_a,.s_b,
            .m_valid(o_valid[1]),.m_ready(o_ready[1]),.m_data(o_data[1]));
    end
    if (USED[2]) begin : g_exp
        sanm_fp_exp u_exp (
            .clk, .rst_n, .s_valid(i_valid[2]),.s_ready(i_ready[2]),.s_a,
            .m_valid(o_valid[2]),.m_ready(o_ready[2]),.m_data(o_data[2]));
    end
    if (USED[3]) begin : g_cast
        sanm_fp_convert #(.OP_MASK(CAST_MASK)) u_cast (
            .clk, .rst_n, .s_valid(i_valid[3]),.s_ready(i_ready[3]),.s_op,.s_a,
            .m_valid(o_valid[3]),.m_ready(o_ready[3]),.m_data(o_data[3]));
    end
    for (genvar k=0;k<4;k++) begin : g_unused
        if (!USED[k]) begin
            assign i_ready[k]=1'b0;
            assign o_valid[k]=1'b0;
            assign o_data[k]='0;
        end
    end
endmodule
