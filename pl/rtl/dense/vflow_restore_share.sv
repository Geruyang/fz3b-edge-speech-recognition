// Exclusive post-matrix restoration for the dense encoder and the CTC tail.
// The owner keeps s_epoch stable throughout its job, including during a flush.
// Payloads are meaningful only with the corresponding valid signal.
module vflow_restore_share #(parameter bit SHARED = 1,
                             parameter bit LOCAL_COMMANDS = 0) (
    input logic clk, rst_n,
    input logic cmd_valid, cmd_owner,
    input logic [1:0] cmd_op,
    input logic [31:0] cmd_epoch,
    output logic cmd_ok, cmd_reject,
    output logic lease_active, lease_owner, draining,
    output logic [31:0] lease_epoch,
    output logic [2:0] pending,
    output logic lease_done, lease_abort,

    input logic enc_s_valid, enc_flush, enc_do_relu,
    output logic enc_s_ready, enc_s_bad,
    input logic [31:0] enc_s_epoch,
    input logic [431:0] enc_dots,
    input logic [511:0] enc_correction, enc_bias,
    input logic [18:0] enc_row_sum,
    input logic [7:0] enc_weight_zero,
    input logic [31:0] enc_product_scale,
    input logic [15:0] enc_s_tag,
    output logic enc_m_valid, enc_progress,
    input logic enc_m_ready,
    output logic [511:0] enc_m_data,
    output logic [31:0] enc_absolute_max,
    output logic [15:0] enc_m_tag,

    input logic ctc_s_valid, ctc_flush,
    output logic ctc_s_ready, ctc_s_bad,
    input logic [31:0] ctc_s_epoch,
    input logic [431:0] ctc_dots,
    input logic [511:0] ctc_correction, ctc_bias,
    input logic [18:0] ctc_row_sum,
    input logic [7:0] ctc_weight_zero,
    input logic [31:0] ctc_product_scale,
    input logic [1:0] ctc_s_tag,
    output logic ctc_m_valid,
    input logic ctc_m_ready,
    output logic [511:0] ctc_m_data,
    output logic [1:0] ctc_m_tag
);
    localparam logic [1:0] CLAIM=0, DRAIN=1, ABORT_JOB=2;
    wire enc_owned = rst_n && lease_active && !lease_owner;
    wire ctc_owned = rst_n && lease_active && lease_owner;
    wire enc_match = enc_s_epoch == lease_epoch;
    wire ctc_match = ctc_s_epoch == lease_epoch;
    wire owner_flush = (enc_owned && enc_match && enc_flush) || (ctc_owned && ctc_match && ctc_flush);
    wire command_matches = lease_active && cmd_owner == lease_owner && cmd_epoch == lease_epoch;
    logic acquire, close_input, cancel;
    if (LOCAL_COMMANDS) begin : g_local_commands
        // The private issuer presents the current epoch for every operation.
        // Increment only the lease register on CLAIM. A rejected claim at
        // 0xffffffff cannot wrap, and no increment reaches DRAIN or ABORT.
        wire request = rst_n && cmd_valid;
        wire abort_match = request && cmd_op == ABORT_JOB && command_matches;
        assign acquire = request && cmd_op == CLAIM && !lease_active &&
                         !(&lease_epoch) && cmd_epoch == lease_epoch;
        assign close_input = request && cmd_op == DRAIN && command_matches &&
                             !draining && !owner_flush;
        assign cancel = owner_flush || abort_match;
        assign cmd_ok = acquire || close_input || abort_match;
        assign cmd_reject = request && !cmd_ok;
    end else begin : g_external_commands
        // Reuse after a counter wrap needs an externally quiesced system reset.
        wire can_claim = !lease_active && !(&lease_epoch) && cmd_epoch == lease_epoch + 32'd1;
        always_comb begin
            cmd_ok = 0;
            if (rst_n && cmd_valid) begin
                case (cmd_op)
                    CLAIM:     cmd_ok = can_claim;
                    DRAIN:     cmd_ok = command_matches && !draining && !owner_flush;
                    ABORT_JOB: cmd_ok = command_matches;
                    default:   cmd_ok = 0;
                endcase
            end
        end
        assign cmd_reject = rst_n && cmd_valid && !cmd_ok;
        assign acquire = cmd_ok && cmd_op == CLAIM;
        assign close_input = cmd_ok && cmd_op == DRAIN;
        assign cancel = owner_flush || (cmd_ok && cmd_op == ABORT_JOB);
    end
    wire taking_rows = !draining && !close_input && !cancel;
    wire enc_allow = enc_owned && enc_match && taking_rows;
    wire ctc_allow = ctc_owned && ctc_match && taking_rows;
    assign enc_s_bad = enc_owned && enc_s_valid && !enc_match;
    assign ctc_s_bad = ctc_owned && ctc_s_valid && !ctc_match;

    typedef struct packed {
        logic [431:0] dots;
        logic [511:0] correction, bias;
        logic [18:0] row_sum;
        logic [7:0] weight_zero;
        logic [31:0] product_scale;
        logic relu;
        logic [15:0] tag;
    } restore_row;
    restore_row enc_row, ctc_row;
    assign enc_row = {enc_dots, enc_correction, enc_bias, enc_row_sum, enc_weight_zero,
                      enc_product_scale, enc_do_relu, enc_s_tag};
    // CTC's 4-entry original tag RAM keeps {tile[10:0],row[7:0]}.
    // Only its two-bit slot identifier crosses the floating-point pipeline.
    assign ctc_row = {ctc_dots, ctc_correction, ctc_bias, ctc_row_sum, ctc_weight_zero,
                      ctc_product_scale, 1'b0, 14'b0, ctc_s_tag};

    localparam int RESTORERS = SHARED ? 1 : 2;
    logic [RESTORERS-1:0] in_ready, out_valid, activity;
    logic [511:0] result [RESTORERS];
    logic [31:0] maximum [RESTORERS];
    logic [15:0] result_tag [RESTORERS];
    wire send_enc = enc_allow && enc_s_valid;
    wire send_ctc = ctc_allow && ctc_s_valid;
    wire receive_enc = enc_owned && !cancel && enc_m_ready;
    wire receive_ctc = ctc_owned && !cancel && ctc_m_ready;

    for (genvar core=0; core<RESTORERS; core++) begin : g_restore
        restore_row selected;
        logic sending, receiving;
        if (SHARED) begin
            assign selected = lease_owner ? ctc_row : enc_row;
            assign sending = send_enc || send_ctc;
            assign receiving = receive_enc || receive_ctc;
        end else if (core == 0) begin
            assign selected = enc_row;
            assign sending = send_enc;
            assign receiving = receive_enc;
        end else begin
            assign selected = ctc_row;
            assign sending = send_ctc;
            assign receiving = receive_ctc;
        end
        sanm_dense_restore_stream restore (
            .clk, .rst_n, .flush(cancel), .start_valid(sending), .start_ready(in_ready[core]),
            .dots(selected.dots), .correction(selected.correction), .bias(selected.bias),
            .row_sum(selected.row_sum), .weight_zero(selected.weight_zero),
            .product_scale(selected.product_scale), .do_relu(selected.relu), .s_tag(selected.tag),
            .valid(out_valid[core]), .ready(receiving), .data(result[core]),
            .absolute_max(maximum[core]), .m_tag(result_tag[core]), .progress(activity[core])
        );
    end
    assign enc_s_ready = enc_allow && in_ready[0];
    assign ctc_s_ready = ctc_allow && in_ready[RESTORERS-1];
    assign enc_m_valid = enc_owned && !cancel && out_valid[0];
    assign ctc_m_valid = ctc_owned && !cancel && out_valid[RESTORERS-1];
    assign enc_progress = enc_owned && !cancel && activity[0];
    assign enc_m_data = result[0];
    assign enc_m_tag = result_tag[0];
    assign enc_absolute_max = maximum[0];
    assign ctc_m_data = result[RESTORERS-1];
    assign ctc_m_tag = result_tag[RESTORERS-1][1:0];

    wire accepted = (enc_s_valid && enc_s_ready) || (ctc_s_valid && ctc_s_ready);
    wire retired = (enc_m_valid && enc_m_ready) || (ctc_m_valid && ctc_m_ready);
    // Every accepted row occupies a slot until the correct consumer accepts its
    // result. Normal lease release includes the final output handshake.
    wire empty_after_retire = pending == 0 || (pending == 1 && retired);
    always_ff @(posedge clk) begin
        lease_done <= 0;
        lease_abort <= 0;
        if (!rst_n) begin
            lease_active <= 0;
            lease_owner <= 0;
            lease_epoch <= 0;
            draining <= 0;
            pending <= 0;
        end else if (cancel) begin
            lease_active <= 0;
            draining <= 0;
            pending <= 0;
            lease_abort <= 1;
        end else if (acquire) begin
            lease_owner <= cmd_owner;
            lease_epoch <= LOCAL_COMMANDS ? lease_epoch + 32'd1 : cmd_epoch;
            lease_active <= 1;
        end else begin
            case ({accepted,retired})
                2'b10: pending <= pending + 1'b1;
                2'b01: pending <= pending - 1'b1;
                default: ;
            endcase
            if (draining || close_input) begin
                if (empty_after_retire) begin
                    lease_active <= 0;
                    draining <= 0;
                    lease_done <= 1;
                end else draining <= 1;
            end
        end
    end
endmodule
