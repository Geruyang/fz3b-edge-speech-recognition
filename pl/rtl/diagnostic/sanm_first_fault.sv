// Passive diagnostic for the native result-2 path. No control or DMA output.
module sanm_first_fault (
    input logic clk, rst_n, start, finish,
    input logic [3:0] phase,
    input logic [6:0][1:0] read_response, write_response,
    input logic [6:0] read_data_error, read_end_error, write_end_error,
    input logic [5:0] actor_error,
    output logic [31:0] record
);
    typedef enum logic [2:0] {
        NONE, READ_RESPONSE, WRITE_RESPONSE, READ_DATA, READ_END, WRITE_END, ACTOR
    } fault_kind_e;

    typedef struct packed {
        fault_kind_e kind;
        logic [2:0] index;
        logic [1:0] response;
    } fault_t;

    logic active;
    logic [23:0] cycles;
    logic [17:0] sampled_ticks;
    logic [3:0] sampled_phase;
    logic [6:0][1:0] read_sample, write_sample;
    logic [6:0] read_data_sample, read_end_sample, write_end_sample;
    logic [5:0] actor_sample;
    logic [6:0] bad_read, bad_write;
    fault_t first;

    function automatic logic [2:0] lowest_index(input logic [6:0] mask);
        unique casez (mask)
            7'b??????1: return 3'd0;
            7'b?????10: return 3'd1;
            7'b????100: return 3'd2;
            7'b???1000: return 3'd3;
            7'b??10000: return 3'd4;
            7'b?100000: return 3'd5;
            default: return 3'd6;
        endcase
    endfunction

    for (genvar port_id = 0; port_id < 7; port_id++) begin : g_resp
        assign bad_read[port_id] = |read_sample[port_id];
        assign bad_write[port_id] = |write_sample[port_id];
    end

    // Select only across events on the same sampled edge. Later cycles cannot
    // replace the first event, even if a different channel reports a new error.
    always_comb begin
        first = '0;
        if (|bad_read) begin
            first.kind = READ_RESPONSE;
            first.index = lowest_index(bad_read);
            first.response = read_sample[first.index];
        end else if (|bad_write) begin
            first.kind = WRITE_RESPONSE;
            first.index = lowest_index(bad_write);
            first.response = write_sample[first.index];
        end else if (|read_data_sample) begin
            first.kind = READ_DATA;
            first.index = lowest_index(read_data_sample);
        end else if (|read_end_sample) begin
            first.kind = READ_END;
            first.index = lowest_index(read_end_sample);
        end else if (|write_end_sample) begin
            first.kind = WRITE_END;
            first.index = lowest_index(write_end_sample);
        end else if (|actor_sample) begin
            first.kind = ACTOR;
            first.index = lowest_index({1'b0, actor_sample});
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n || start) begin
            active <= rst_n && start;
            cycles <= '0;
            record <= '0;
            read_sample <= '0;
            write_sample <= '0;
            read_data_sample <= '0;
            read_end_sample <= '0;
            write_end_sample <= '0;
            actor_sample <= '0;
            sampled_ticks <= '0;
            sampled_phase <= '0;
        end else if (active) begin
            if (!(&cycles)) cycles <= cycles + 1'b1;
            read_sample <= read_response;
            write_sample <= write_response;
            read_data_sample <= read_data_error;
            read_end_sample <= read_end_error;
            write_end_sample <= write_end_error;
            actor_sample <= actor_error;
            sampled_ticks <= cycles[23:6];
            sampled_phase <= phase;
            if (record == 0 && first.kind != NONE)
                record <= {2'b01, sampled_phase, first.kind, first.index, first.response, sampled_ticks};
            if (finish) active <= 1'b0;
        end
    end
endmodule
