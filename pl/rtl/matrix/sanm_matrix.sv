module sanm_matrix #(
    parameter int ROW_PAIRS = 8,
    parameter int RET_ROWS = (ROW_PAIRS == 8 ? 4 : 6)
) (
    input  logic                         clk,
    input  logic                         rst,
    input  logic                         flush,
    input  logic                         cmd_valid,
    output logic                         cmd_ready,
    input  logic [11:0]                  cmd_steps,
    input  logic [2*ROW_PAIRS-1:0]       cmd_row_mask,
    input  logic [15:0]                  cmd_tag,
    input  logic                         issue_valid,
    output logic                         issue_ready,
    input  logic [16*ROW_PAIRS-1:0]      issue_activations,
    input  logic [127:0]                 issue_weights_lo,
    input  logic [127:0]                 issue_weights_hi,
    input  logic [1:0]                   issue_keep,
    output logic                         issue_fire,
    output logic [8:0]                   issue_mac_slots,
    output logic                         ret_valid,
    input  logic                         ret_ready,
    output logic [RET_ROWS*16*27-1:0]   ret_data,
    output logic [RET_ROWS-1:0]         ret_row_mask,
    output logic [1:0]                  ret_phase,
    output logic [15:0]                 ret_tag,
    output logic                        ret_last
);
    localparam int PHASES = (ROW_PAIRS == 8 ? 4 : 3);
    localparam int PAIRS_PER_PHASE = RET_ROWS/2;
    localparam int LOW_PAIRS = (ROW_PAIRS == 8 ? 4 : 5);
    localparam logic [1:0] LAST_PHASE = 2'(PHASES-1);
    typedef enum logic [2:0] {IDLE, ISSUE, PAD, DRAIN, RETIRE} state_type;
    state_type state;
    logic [11:0] remaining;
    logic [2*ROW_PAIRS-1:0] row_mask;
    logic [4:0] first_flow_rows, second_flow_rows;
    logic [1:0] digit_step;
    logic initial_digit;
    wire reset_controls = rst || flush;
    wire real_beat = issue_ready && issue_valid;
    wire pipe_beat = real_beat || (state == PAD && !reset_controls);
    wire digit_end = digit_step == 3;
    wire terminal_digit = digit_end && (state == PAD || (remaining == 1));
    wire [4:0] effective_rows = (issue_keep[0] ? first_flow_rows : 5'd0)
                               + (issue_keep[1] ? second_flow_rows : 5'd0);

    assign cmd_ready = (state == IDLE) && !reset_controls && (cmd_steps <= 12'd2048);
    assign issue_ready = (state == ISSUE) && !reset_controls;
    assign issue_fire = real_beat && (effective_rows != 0);
    assign issue_mac_slots = issue_fire ? {effective_rows, 4'b0} : 9'd0;
    assign ret_valid = (state == RETIRE) && !reset_controls;
    assign ret_last = ret_phase == LAST_PHASE;

    wire [PAIRS_PER_PHASE*4-1:0] cluster_done;
    for (genvar pair_position = 0; pair_position < PAIRS_PER_PHASE; pair_position++) begin : pairs
        for (genvar column_group = 0; column_group < 4; column_group++) begin : column_groups
            wire [PHASES*16-1:0] activation_words;
            wire [PHASES*32-1:0] weight_words;
            wire [8*27-1:0] sums;
            for (genvar phase = 0; phase < PHASES; phase++) begin : inputs_by_phase
                localparam int PAIR = phase*PAIRS_PER_PHASE + pair_position;
                localparam int FLOW = (PAIR < LOW_PAIRS ? 0 : 1);
                wire keep_pair = (state != PAD) && issue_keep[FLOW];
                for (genvar row = 0; row < 2; row++) begin : mask_rows
                    localparam int INPUT_ROW = PAIR*2 + row;
                    assign activation_words[16*phase + 8*row+:8] =
                        (keep_pair && row_mask[INPUT_ROW]) ? issue_activations[8*INPUT_ROW+:8] : 8'h0;
                end
                if (FLOW == 0) begin : low_flow
                    assign weight_words[32*phase+:32] = issue_weights_lo[32*column_group+:32];
                end else begin : high_flow
                    assign weight_words[32*phase+:32] = issue_weights_hi[32*column_group+:32];
                end
            end
            localparam int CLUSTER = 4*pair_position + column_group;
            sanm_matrix_cluster #(.PHASES(PHASES)) cluster (
                .clk(clk), .cancel(reset_controls), .beat(pipe_beat),
                .begin_digit(digit_step == 0), .end_digit(digit_end),
                .first_digit(initial_digit), .last_digit(terminal_digit),
                .activations(activation_words), .weights(weight_words), .retire_phase(ret_phase),
                .done(cluster_done[CLUSTER]), .retire_sums(sums)
            );
            for (genvar row = 0; row < 2; row++) begin : output_rows
                for (genvar col = 0; col < 4; col++) begin : output_columns
                    localparam int OUTPUT_CELL = ((pair_position*2+row)*16 + column_group*4 + col);
                    assign ret_data[27*OUTPUT_CELL+:27] = sums[27*(4*row+col)+:27];
                end
            end
        end
    end

    always_comb begin
        case (ret_phase)
            0: ret_row_mask = row_mask[0+:RET_ROWS];
            1: ret_row_mask = row_mask[RET_ROWS+:RET_ROWS];
            2: ret_row_mask = row_mask[2*RET_ROWS+:RET_ROWS];
            3: ret_row_mask = RET_ROWS'(row_mask >> (3*RET_ROWS));
        endcase
    end

    always_ff @(posedge clk) begin
        if (reset_controls) begin
            state <= IDLE;
            ret_phase <= 0;
            initial_digit <= 1;
            digit_step <= 0;
        end else begin
            case (state)
                IDLE: if (cmd_valid && cmd_ready) begin
                    remaining <= cmd_steps;
                    row_mask <= cmd_row_mask;
                    first_flow_rows <= 5'($countones(cmd_row_mask[2*LOW_PAIRS-1:0]));
                    second_flow_rows <= 5'($countones(cmd_row_mask[2*ROW_PAIRS-1:2*LOW_PAIRS]));
                    ret_tag <= cmd_tag;
                    ret_phase <= 0;
                    digit_step <= 0;
                    initial_digit <= 1;
                    state <= (cmd_steps == 0) ? PAD : ISSUE;
                end
                ISSUE: if (real_beat) begin
                    remaining <= remaining - 1'b1;
                    if (remaining == 1)
                        state <= digit_end ? DRAIN : PAD;
                end
                PAD: if (digit_end)
                    state <= DRAIN;
                // Clusters have no local stalls and receive the same token.
                // Their reductions finish on the same edge.
                DRAIN: if (cluster_done[0])
                    state <= RETIRE;
                RETIRE: if (ret_ready) begin
                    if (ret_last)
                        state <= IDLE;
                    else
                        ret_phase <= ret_phase + 1'b1;
                end
                default: state <= IDLE;
            endcase
            if (pipe_beat) begin
                digit_step <= digit_step + 1'b1;
                if (digit_end)
                    initial_digit <= 0;
            end
        end
    end
endmodule
