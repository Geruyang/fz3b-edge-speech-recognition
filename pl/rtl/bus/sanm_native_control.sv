`timescale 1ns/1ps

module sanm_native_control (
    input  logic               clk,
    input  logic               rst_n,
    input  logic [7:0]         s_axi_awaddr,
    input  logic               s_axi_awvalid,
    output logic               s_axi_awready,
    input  logic [31:0]        s_axi_wdata,
    input  logic [3:0]         s_axi_wstrb,
    input  logic               s_axi_wvalid,
    output logic               s_axi_wready,
    output logic [1:0]         s_axi_bresp,
    output logic               s_axi_bvalid,
    input  logic               s_axi_bready,
    input  logic [7:0]         s_axi_araddr,
    input  logic               s_axi_arvalid,
    output logic               s_axi_arready,
    output logic [31:0]        s_axi_rdata,
    output logic [1:0]         s_axi_rresp,
    output logic               s_axi_rvalid,
    input  logic               s_axi_rready,
    output logic               interrupt,
    output logic               start_valid,
    input  logic               start_ready,
    output logic [11:0][31:0]  args,
    input  logic               finish_valid,
    input  logic [31:0]        finish_status
);
    localparam logic [7:0] CTRL = 8'h00, GIE = 8'h04, IER = 8'h08,
                           ISR = 8'h0c, RESULT = 8'h10;

    // Constant per-index decode: the outer sequencer also writes the reserved
    // upper address words. Those writes acknowledge normally and read as zero.
    function automatic logic [7:0] arg_addr(input int index);
        if (index < 9) return 8'(24 + 12*index);
        return 8'(132 + 8*(index-9));
    endfunction

    logic have_aw, have_w;
    logic [7:0] write_addr;
    logic [31:0] write_data;
    logic [3:0] write_strobe;
    logic requested, running, restart, done_seen, ready_seen;
    logic gie_enable;
    logic [1:0] irq_enable, irq_status, toggles;
    logic [31:0] result;
    logic [11:0] arg_select;
    logic write_fire, read_fire, ctrl_write, accepted, finished;

    assign s_axi_awready = rst_n && !have_aw && !s_axi_bvalid;
    assign s_axi_wready  = rst_n && !have_w  && !s_axi_bvalid;
    assign s_axi_arready = rst_n && !s_axi_rvalid;
    assign s_axi_bresp = 2'b00;
    assign s_axi_rresp = 2'b00;
    assign read_fire = s_axi_arvalid && s_axi_arready;
    // Preserve the offered argument vector when the computation stalls at start.
    assign write_fire = have_aw && have_w && (!(|arg_select) || !start_valid || start_ready);
    assign ctrl_write = write_fire && write_addr == CTRL && write_strobe[0];
    assign toggles = (write_fire && write_addr == ISR && write_strobe[0]) ? write_data[1:0] : 2'b00;
    assign start_valid = rst_n && requested && !running;
    assign accepted = start_valid && start_ready;
    assign finished = finish_valid && (running || accepted);
    assign interrupt = gie_enable && (|irq_status);

    for (genvar arg_index=0; arg_index<12; arg_index++) begin : g_argument
        assign arg_select[arg_index] = write_addr == arg_addr(arg_index);
        always_ff @(posedge clk) begin
            if (!rst_n) args[arg_index] <= '0;
            else if (write_fire && arg_select[arg_index]) begin
                for (int lane=0; lane<4; lane++)
                    if (write_strobe[lane]) args[arg_index][lane*8 +: 8] <= write_data[lane*8 +: 8];
            end
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            have_aw <= 1'b0;
            have_w <= 1'b0;
            s_axi_bvalid <= 1'b0;
            s_axi_rvalid <= 1'b0;
        end else begin
            if (s_axi_awvalid && s_axi_awready) begin
                have_aw <= 1'b1;
                write_addr <= s_axi_awaddr;
            end
            if (s_axi_wvalid && s_axi_wready) begin
                have_w <= 1'b1;
                write_data <= s_axi_wdata;
                write_strobe <= s_axi_wstrb;
            end
            if (s_axi_bvalid && s_axi_bready) s_axi_bvalid <= 1'b0;
            if (write_fire) begin
                have_aw <= 1'b0;
                have_w <= 1'b0;
                s_axi_bvalid <= 1'b1;
            end
            if (s_axi_rvalid && s_axi_rready) s_axi_rvalid <= 1'b0;
            if (read_fire) begin
                s_axi_rvalid <= 1'b1;
                unique case (s_axi_araddr)
                    CTRL: s_axi_rdata <= {22'b0, interrupt, 1'b0, restart, 3'b0,
                                           ready_seen, !(running || requested), done_seen, requested};
                    GIE: s_axi_rdata <= {31'b0, gie_enable};
                    IER: s_axi_rdata <= {30'b0, irq_enable};
                    ISR: s_axi_rdata <= {30'b0, irq_status};
                    RESULT: s_axi_rdata <= result;
                    default: begin
                        s_axi_rdata <= '0;
                        for (int index=0; index<12; index++)
                            if (s_axi_araddr == arg_addr(index)) s_axi_rdata <= args[index];
                    end
                endcase
            end
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            requested <= 1'b0;
            running <= 1'b0;
            restart <= 1'b0;
            done_seen <= 1'b0;
            ready_seen <= 1'b0;
            irq_enable <= '0;
            gie_enable <= 1'b0;
            irq_status <= '0;
            result <= '0;
        end else begin
            if (accepted) running <= 1'b1;
            if (finished) begin
                running <= 1'b0;
                result <= finish_status;
                // The legacy nonoverlapping core signals ap_ready at retirement.
                // Keep the public start bit set until then, issue only once inside.
                requested <= restart;
            end
            if (ctrl_write) begin
                restart <= write_data[7];
                if (write_data[0]) requested <= 1'b1;
            end
            if (read_fire && s_axi_araddr == CTRL) begin
                done_seen <= 1'b0;
                ready_seen <= 1'b0;
            end
            if (finished && !restart) begin
                done_seen <= 1'b1;
                ready_seen <= 1'b1;
            end
            if (write_fire && write_strobe[0]) begin
                if (write_addr == GIE) gie_enable <= write_data[0];
                if (write_addr == IER) irq_enable <= write_data[1:0];
            end
            // An enabled completion at the same edge as a toggle wins.
            irq_status <= (irq_status ^ toggles) | ({2{finished}} & irq_enable);
        end
    end
endmodule
