`timescale 1ns/1ps

// Each DDR port has independent owners for its logical read and write.
// A port adapter retires a logical command only after all of its AXI bursts.
module sanm_native_fabric #(
    parameter int ACTORS = 6,
    parameter logic [ACTORS-1:0][6:0] RD_ACCESS = '1,
    parameter logic [ACTORS-1:0][6:0] WR_ACCESS = '1
) (
    input  logic clk,
    input  logic rst_n,
    input  logic abort,
    output logic drained,

    input  logic [ACTORS-1:0][6:0]           a_rd_cmd_valid,
    output logic [ACTORS-1:0][6:0]           a_rd_cmd_ready,
    input  logic [ACTORS-1:0][6:0][31:0]     a_rd_addr,
    input  logic [ACTORS-1:0][6:0][15:0]     a_rd_beats,
    output logic [ACTORS-1:0][6:0]           a_rd_valid,
    input  logic [ACTORS-1:0][6:0]           a_rd_ready,
    output logic [ACTORS-1:0][6:0][127:0]    a_rd_data,
    output logic [ACTORS-1:0][6:0]           a_rd_last,
    output logic [ACTORS-1:0][6:0]           a_rd_error,
    output logic [ACTORS-1:0][6:0]           a_rd_done_valid,
    input  logic [ACTORS-1:0][6:0]           a_rd_done_ready,
    output logic [ACTORS-1:0][6:0]           a_rd_done_error,

    input  logic [ACTORS-1:0][6:0]           a_wr_cmd_valid,
    output logic [ACTORS-1:0][6:0]           a_wr_cmd_ready,
    input  logic [ACTORS-1:0][6:0][31:0]     a_wr_addr,
    input  logic [ACTORS-1:0][6:0][15:0]     a_wr_beats,
    input  logic [ACTORS-1:0][1:0]           a_wr_row_mode,
    input  logic [ACTORS-1:0][6:0]           a_wr_valid,
    output logic [ACTORS-1:0][6:0]           a_wr_ready,
    input  logic [ACTORS-1:0][6:0][127:0]    a_wr_data,
    input  logic [ACTORS-1:0][6:0][15:0]     a_wr_strb,
    input  logic [ACTORS-1:0][6:0]           a_wr_last,
    output logic [ACTORS-1:0][6:0]           a_wr_done_valid,
    input  logic [ACTORS-1:0][6:0]           a_wr_done_ready,
    output logic [ACTORS-1:0][6:0]           a_wr_done_error,

    output logic [6:0]          rd_cmd_valid,
    input  logic [6:0]          rd_cmd_ready,
    output logic [6:0][31:0]    rd_addr,
    output logic [6:0][15:0]    rd_beats,
    input  logic [6:0]          rd_valid,
    output logic [6:0]          rd_ready,
    input  logic [6:0][127:0]   rd_data,
    input  logic [6:0]          rd_last,
    input  logic [6:0]          rd_error,
    input  logic [6:0]          rd_done_valid,
    output logic [6:0]          rd_done_ready,
    input  logic [6:0]          rd_done_error,

    output logic [6:0]          wr_cmd_valid,
    input  logic [6:0]          wr_cmd_ready,
    output logic [6:0][31:0]    wr_addr,
    output logic [6:0][15:0]    wr_beats,
    output logic [1:0]          wr_row_mode,
    output logic                wr_row_abort,
    output logic [6:0]          wr_valid,
    input  logic [6:0]          wr_ready,
    output logic [6:0][127:0]   wr_data,
    output logic [6:0][15:0]    wr_strb,
    output logic [6:0]          wr_last,
    input  logic [6:0]          wr_done_valid,
    output logic [6:0]          wr_done_ready,
    input  logic [6:0]          wr_done_error
);
    typedef enum logic [1:0] {IDLE, SEND_COMMAND, ACTIVE} state_e;

    logic [6:0] read_idle, write_idle;
    logic aborting, cancel;

    assign drained = (&read_idle) && (&write_idle);
    assign cancel = abort || aborting;
    assign wr_row_abort = cancel;

    // A short abort pulse also drains all accepted physical commands.
    always_ff @(posedge clk) begin
        if (!rst_n) aborting <= 1'b0;
        else if (abort) aborting <= 1'b1;
        else if (drained) aborting <= 1'b0;
    end

    function automatic logic [ACTORS-1:0] choose(
        input logic [ACTORS-1:0] request,
        input logic [ACTORS-1:0] after_last
    );
        logic [ACTORS-1:0] eligible;
        eligible = request & after_last;
        if (eligible == '0) eligible = request;
        return eligible & (~eligible + 1'b1);
    endfunction

    for (genvar port_id = 0; port_id < 7; port_id++) begin : g_port
        state_e read_state, write_state;
        logic [ACTORS-1:0] read_owner, write_owner;
        logic [ACTORS-1:0] read_priority, write_priority;
        logic [ACTORS-1:0] read_request, write_request;
        logic [ACTORS-1:0] read_grant, write_grant;
        logic [ACTORS-1:0] read_take, read_finish, write_finish, write_source;
        logic [31:0] next_rd_addr, next_wr_addr;
        logic [15:0] next_rd_beats, next_wr_beats;

        // Count beats still owed by the actor, including zero-strobe beats
        // that fabric must generate if the owner aborts.
        logic [15:0] source_remaining;
        logic source_open, skid_valid, skid_last;
        logic [127:0] skid_data;
        logic [15:0] skid_strb;
        logic beat_valid, beat_push, beat_pop, accept_beat, actor_last, beat_last;
        logic [127:0] beat_data, actor_data;
        logic [15:0] beat_strb, actor_strb;

        assign read_idle[port_id] = read_state == IDLE;
        assign write_idle[port_id] = write_state == IDLE;
        assign read_grant = choose(read_request, read_priority);
        assign write_grant = choose(write_request, write_priority);

        if (port_id == 6) begin : g_row_layout
            logic [1:0] granted_mode;
            always_comb begin
                granted_mode = '0;
                for (int i = 0; i < ACTORS; i++)
                    if (write_grant[i]) granted_mode |= a_wr_row_mode[i];
            end
            always_ff @(posedge clk) begin
                if (!rst_n) wr_row_mode <= '0;
                else if (!cancel && write_state == IDLE && write_grant != '0)
                    wr_row_mode <= granted_mode;
            end
        end

        assign rd_cmd_valid[port_id] = rst_n && read_state == SEND_COMMAND;
        assign rd_ready[port_id] = rst_n && read_state == ACTIVE && (cancel || (|read_take));
        assign rd_done_ready[port_id] = rst_n && read_state == ACTIVE && (cancel || (|read_finish));

        assign wr_cmd_valid[port_id] = rst_n && write_state == SEND_COMMAND;
        assign wr_done_ready[port_id] = rst_n && write_state == ACTIVE && (cancel || (|write_finish));
        assign beat_pop = wr_valid[port_id] && wr_ready[port_id];
        assign beat_push = accept_beat && (|write_source);
        // Reserve the second slot before declaring ready. The adapter's
        // ready, which includes AXI WREADY, is local to these two slots.
        assign accept_beat = rst_n && write_state == ACTIVE && !cancel && !wr_done_valid[port_id] &&
                             source_open && !skid_valid;
        assign wr_valid[port_id] = rst_n && write_state == ACTIVE && !wr_done_valid[port_id] &&
                                   (beat_valid || (cancel && source_open));
        assign wr_data[port_id] = beat_valid ? beat_data : '0;
        assign wr_strb[port_id] = beat_valid ? beat_strb : '0;
        // Preserve the source's LAST semantics so the port can report a
        // malformed logical write. Only fabric-generated padding uses count.
        assign wr_last[port_id] = beat_valid ? beat_last : (source_remaining == 16'd1);

        for (genvar actor = 0; actor < ACTORS; actor++) begin : g_actor
            logic read_reply, write_reply;
            assign read_request[actor] = RD_ACCESS[actor][port_id] && a_rd_cmd_valid[actor][port_id];
            assign write_request[actor] = WR_ACCESS[actor][port_id] && a_wr_cmd_valid[actor][port_id];
            assign a_rd_cmd_ready[actor][port_id] = rst_n && !cancel && read_idle[port_id] && read_grant[actor];
            assign a_wr_cmd_ready[actor][port_id] = rst_n && !cancel && write_idle[port_id] && write_grant[actor];

            assign read_reply = rst_n && !cancel && read_state == ACTIVE && read_owner[actor];
            assign read_take[actor] = read_owner[actor] && a_rd_ready[actor][port_id];
            assign read_finish[actor] = read_owner[actor] && a_rd_done_ready[actor][port_id];
            // Only the active owner can observe a valid beat or completion.
            // Payload is shared as a wire; valid selects the receiving actor.
            assign a_rd_valid[actor][port_id] = read_reply && rd_valid[port_id];
            assign a_rd_data[actor][port_id] = RD_ACCESS[actor][port_id] ? rd_data[port_id] : '0;
            assign a_rd_last[actor][port_id] = a_rd_valid[actor][port_id] && rd_last[port_id];
            assign a_rd_error[actor][port_id] = a_rd_valid[actor][port_id] && rd_error[port_id];
            assign a_rd_done_valid[actor][port_id] = read_reply && rd_done_valid[port_id];
            assign a_rd_done_error[actor][port_id] = a_rd_done_valid[actor][port_id] && rd_done_error[port_id];

            assign write_reply = rst_n && !cancel && write_state == ACTIVE && write_owner[actor];
            assign write_source[actor] = write_owner[actor] && a_wr_valid[actor][port_id];
            assign write_finish[actor] = write_owner[actor] && a_wr_done_ready[actor][port_id];
            assign a_wr_ready[actor][port_id] = accept_beat && write_owner[actor];
            assign a_wr_done_valid[actor][port_id] = write_reply && wr_done_valid[port_id];
            assign a_wr_done_error[actor][port_id] = a_wr_done_valid[actor][port_id] && wr_done_error[port_id];
        end

        always_comb begin
            next_rd_addr = '0;
            next_rd_beats = '0;
            next_wr_addr = '0;
            next_wr_beats = '0;
            actor_data = '0;
            actor_strb = '0;
            actor_last = 1'b0;
            for (int i = 0; i < ACTORS; i++) begin
                if (read_grant[i]) begin
                    next_rd_addr |= a_rd_addr[i][port_id];
                    next_rd_beats |= a_rd_beats[i][port_id];
                end
                if (write_grant[i]) begin
                    next_wr_addr |= a_wr_addr[i][port_id];
                    next_wr_beats |= a_wr_beats[i][port_id];
                end
                if (write_owner[i]) begin
                    actor_data |= a_wr_data[i][port_id];
                    actor_strb |= a_wr_strb[i][port_id];
                    actor_last |= a_wr_last[i][port_id];
                end
            end
        end

        always_ff @(posedge clk) begin
            if (!rst_n) begin
                read_state <= IDLE;
                read_owner <= '0;
                read_priority <= '1;
                rd_addr[port_id] <= '0;
                rd_beats[port_id] <= '0;
            end else begin
                unique case (read_state)
                    IDLE: if (!cancel && read_grant != '0) begin
                        read_owner <= read_grant;
                        read_priority <= ~(read_grant | (read_grant - 1'b1));
                        rd_addr[port_id] <= next_rd_addr;
                        rd_beats[port_id] <= next_rd_beats;
                        read_state <= SEND_COMMAND;
                    end
                    SEND_COMMAND: if (rd_cmd_ready[port_id]) read_state <= ACTIVE;
                    ACTIVE: if (rd_done_valid[port_id] && rd_done_ready[port_id]) read_state <= IDLE;
                    default: read_state <= IDLE;
                endcase
            end
        end

        always_ff @(posedge clk) begin
            if (!rst_n) begin
                write_state <= IDLE;
                write_owner <= '0;
                write_priority <= '1;
                wr_addr[port_id] <= '0;
                wr_beats[port_id] <= '0;
                source_remaining <= '0;
                source_open <= 1'b0;
                beat_valid <= 1'b0;
                skid_valid <= 1'b0;
            end else begin
                unique case (write_state)
                    IDLE: if (!cancel && write_grant != '0) begin
                        write_owner <= write_grant;
                        write_priority <= ~(write_grant | (write_grant - 1'b1));
                        wr_addr[port_id] <= next_wr_addr;
                        wr_beats[port_id] <= next_wr_beats;
                        source_remaining <= next_wr_beats;
                        source_open <= next_wr_beats != 0;
                        write_state <= SEND_COMMAND;
                    end
                    SEND_COMMAND: if (wr_cmd_ready[port_id]) write_state <= ACTIVE;
                    ACTIVE: begin
                        if (beat_push || (beat_pop && !beat_valid)) begin
                            source_remaining <= source_remaining - 1'b1;
                            source_open <= source_remaining != 16'd1;
                        end
                        // Flow through the front register when the queue is
                        // empty or drains. A stall stores exactly one extra
                        // accepted beat, retaining data, byte lanes and LAST.
                        if (beat_pop && skid_valid) begin
                            beat_data <= skid_data;
                            beat_strb <= skid_strb;
                            beat_last <= skid_last;
                            skid_valid <= 1'b0;
                        end else if (beat_push && (!beat_valid || beat_pop)) begin
                            beat_data <= actor_data;
                            beat_strb <= actor_strb;
                            beat_last <= actor_last;
                            beat_valid <= 1'b1;
                        end else if (beat_push) begin
                            skid_data <= actor_data;
                            skid_strb <= actor_strb;
                            skid_last <= actor_last;
                            skid_valid <= 1'b1;
                        end else if (beat_pop) beat_valid <= 1'b0;
                        if (wr_done_valid[port_id] && wr_done_ready[port_id]) begin
                            beat_valid <= 1'b0;
                            skid_valid <= 1'b0;
                            source_open <= 1'b0;
                            write_state <= IDLE;
                        end
                    end
                    default: write_state <= IDLE;
                endcase
            end
        end
    end
endmodule
