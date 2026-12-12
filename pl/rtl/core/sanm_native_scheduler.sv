// Stage commands are level-based. The three QKV consumers may accept their
// starts and return their completions on three different clocks.
module sanm_native_scheduler (
    input  logic clk, rst_n, start_valid,
    output logic start_ready,
    input  logic [11:0][31:0] args,
    output logic [11:0][31:0] job,
    output logic [31:0] epoch,
    output logic [3:0] phase,
    output logic [5:0] cfg_valid,
    input  logic [5:0] cfg_ready,
    input  logic [5:0] done_valid,
    output logic [5:0] done_ready,
    input  logic [5:0] done_error,
    input  logic fabric_drained, transfer_fault,
    output logic abort_bus, clear_actors, busy,
    output logic [5:0] actor_active,
    output logic finish_valid,
    output logic [31:0] finish_status
);
    typedef enum logic [3:0] {IDLE, VALIDATE, ARM, RUN, JOIN_BUS,
                              FAILURE_DRAIN, CLEAR, REPORT, CTC_CHECK} state_t;
    state_t state;
    logic [5:0] pending, running;
    wire [5:0] issued = cfg_valid & cfg_ready;
    wire [5:0] completed = done_valid & done_ready;
    wire [5:0] next_pending = pending & ~issued;
    wire [5:0] next_running = (running | issued) & ~completed;

    function automatic logic [5:0] required_actors(input logic [3:0] step);
        case (step)
            0,7,9: return 6'b000001;
            1,4: return 6'b000100;
            2:   return 6'b011010;
            3,5,6: return 6'b000010;
            8:   return 6'b100000;
            default: return '0;
        endcase
    endfunction

    wire guard_done, guard_accepted;
    sanm_ctc_range_guard guard (
        .clk, .rst_n, .job,
        .start(state == VALIDATE && job[11] == 32'h43544301),
        .done(guard_done), .accepted(guard_accepted)
    );

    assign start_ready = state == IDLE;
    assign cfg_valid = state == RUN ? pending : '0;
    assign done_ready = state == RUN ? running : '0;
    assign actor_active = running;
    assign abort_bus = (state == FAILURE_DRAIN) || (state == CLEAR);
    assign clear_actors = state == CLEAR;
    assign finish_valid = state == REPORT;
    assign busy = state != IDLE;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state <= IDLE;
            phase <= '0;
            epoch <= '0;
            pending <= '0;
            running <= '0;
            finish_status <= '0;
        end else begin
            case (state)
                IDLE: if (start_valid) begin
                    job <= args;
                    epoch <= epoch + 1'b1;
                    phase <= '0;
                    finish_status <= '0;
                    state <= VALIDATE;
                end
                VALIDATE: begin
                    if (job[11] == 32'h43544301) begin
                        phase <= 4'd9;
                        state <= CTC_CHECK;
                    end else if ((job[9] == 0) || (job[9] > 192) ||
                        (job[10] == 0) || (job[10] > job[9]) ||
                        ((job[11] != 512) && (job[11] != 560))) begin
                        finish_status <= 32'd1;
                        state <= REPORT;
                    end else state <= ARM;
                end
                CTC_CHECK: if (guard_done) begin
                    if (guard_accepted) state <= ARM;
                    else begin
                        finish_status <= 32'd1;
                        state <= REPORT;
                    end
                end
                ARM: begin
                    pending <= required_actors(phase);
                    running <= '0;
                    state <= RUN;
                end
                RUN: begin
                    pending <= next_pending;
                    running <= next_running;
                    if (transfer_fault || (|(completed & done_error))) begin
                        finish_status <= 32'd2;
                        state <= FAILURE_DRAIN;
                    end else if ((next_pending == 0) && (next_running == 0)) begin
                        state <= JOIN_BUS;
                    end
                end
                JOIN_BUS: if (transfer_fault) begin
                    finish_status <= 32'd2;
                    state <= FAILURE_DRAIN;
                end else if (fabric_drained) begin
                    if (phase >= 8) state <= REPORT;
                    else begin
                        phase <= phase + 1'b1;
                        state <= ARM;
                    end
                end
                FAILURE_DRAIN: if (fabric_drained) state <= CLEAR;
                CLEAR: begin
                    running <= '0;
                    pending <= '0;
                    state <= REPORT;
                end
                REPORT: state <= IDLE;
                default: state <= FAILURE_DRAIN;
            endcase
        end
    end
endmodule
