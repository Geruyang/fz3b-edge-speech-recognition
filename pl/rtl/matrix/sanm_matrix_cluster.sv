// A group of four columns. Each accumulator lane serves the same position
// in every selected row-pair phase, so only one pair's adders are instantiated.
(* KEEP_HIERARCHY = "yes" *)
module sanm_matrix_cluster #(
    parameter int PHASES = 4
) (
    input  logic                    clk,
    input  logic                    cancel,
    input  logic                    beat,
    input  logic                    begin_digit,
    input  logic                    end_digit,
    input  logic                    first_digit,
    input  logic                    last_digit,
    input  logic [PHASES*16-1:0]   activations,
    input  logic [PHASES*32-1:0]   weights,
    input  logic [1:0]             retire_phase,
    output logic                    done,
    output logic [8*27-1:0]        retire_sums
);
    logic [PHASES-1:0] capture_valid, capture_first, capture_last;
    wire [143:0] captured [PHASES];
    for (genvar phase = 0; phase < PHASES; phase++) begin : quads
        sanm_matrix_quad quad (
            .clk(clk), .cancel(cancel), .beat(beat),
            .begin_digit(begin_digit), .end_digit(end_digit),
            .first_digit(first_digit), .last_digit(last_digit),
            .activations(activations[16*phase+:16]), .weights(weights[32*phase+:32]),
            .captured_digit(capture_valid[phase]), .captured_first(capture_first[phase]),
            .captured_last(capture_last[phase]), .captured(captured[phase])
        );
    end

    wire [1:0] reducer_done;
    assign done = reducer_done[0];
    for (genvar half = 0; half < 2; half++) begin : reducers
        wire [PHASES*72-1:0] pairs_of_digits;
        wire [4*27-1:0] sums;
        for (genvar phase = 0; phase < PHASES; phase++) begin : captured_phases
            assign pairs_of_digits[72*phase+:72] = captured[phase][72*half+:72];
        end
        sanm_matrix_reducer #(.PHASES(PHASES)) reducer (
            .clk(clk), .cancel(cancel), .new_digit(capture_valid[0]),
            .new_first(capture_first[0]), .new_last(capture_last[0]),
            .captured(pairs_of_digits), .retire_phase(retire_phase),
            .done(reducer_done[half]), .retire_sums(sums)
        );
        for (genvar row = 0; row < 2; row++) begin : retired_rows
            assign retire_sums[27*(4*row + 2*half)+:54] = sums[54*row+:54];
        end
    end
endmodule

// Limit the local phase/read/accumulation control cone to two columns.
(* KEEP_HIERARCHY = "yes" *)
module sanm_matrix_reducer #(
    parameter int PHASES = 4
) (
    input  logic                  clk,
    input  logic                  cancel,
    input  logic                  new_digit,
    input  logic                  new_first,
    input  logic                  new_last,
    input  logic [PHASES*72-1:0]  captured,
    input  logic [1:0]           retire_phase,
    output logic                  done,
    output logic [4*27-1:0]      retire_sums
);
    (* DONT_TOUCH = "yes" *) logic reducing;
    (* DONT_TOUCH = "yes" *) logic [1:0] phase_index;
    logic skip_previous, final_digit;
    (* ram_style = "distributed" *) logic [4*27-1:0] totals [PHASES];
    localparam logic [1:0] LAST_PHASE = 2'(PHASES-1);
    wire do_reduce = reducing || new_digit;
    wire [1:0] active_phase = reducing ? phase_index : 2'd0;
    wire [1:0] read_phase = do_reduce ? active_phase : retire_phase;
    wire use_zero = reducing ? skip_previous : new_first;
    wire [4*27-1:0] previous = totals[read_phase];
    wire [71:0] packet = captured[72*active_phase+:72];
    wire [4*27-1:0] updated;
    assign retire_sums = previous;

    for (genvar row = 0; row < 2; row++) begin : rows
        for (genvar column = 0; column < 2; column++) begin : columns
            localparam int PARTIAL_BIT = 36*column + 18*row;
            localparam int TOTAL_BIT = 27*(2*row + column);
            wire [26:0] digit = {9'b0, packet[PARTIAL_BIT+:18]};
            wire [26:0] old_sum = previous[TOTAL_BIT+:27];
            assign updated[TOTAL_BIT+:27] = digit + (use_zero ? 27'd0 : old_sum);
        end
    end

    always_ff @(posedge clk) begin
        if (cancel) begin
            reducing <= 0;
            phase_index <= 0;
            done <= 0;
        end else begin
            done <= 0;
            if (do_reduce) begin
                totals[active_phase] <= updated;
                if (active_phase == LAST_PHASE) begin
                    done <= final_digit;
                    phase_index <= 0;
                    reducing <= 0;
                end else begin
                    phase_index <= active_phase + 1'b1;
                    reducing <= 1;
                end
                // Consume phase 0 on the first edge after the capture.
                // Phase 3 may then commit on the next capture edge.
                if (!reducing) begin
                    skip_previous <= new_first;
                    final_digit <= new_last;
                end
            end
        end
    end
endmodule
