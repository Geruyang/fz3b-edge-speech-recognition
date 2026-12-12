`timescale 1ns/1ps

module fz_sanm_job #(
    parameter logic [95:0] BUILD_ID = 96'h0,
    parameter int REGISTER_TIMEOUT_CYCLES = 1048576
) (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 ctrl_clk CLK",
       X_INTERFACE_PARAMETER = "XIL_INTERFACENAME ctrl_clk, ASSOCIATED_BUSIF S_AXI, ASSOCIATED_RESET ctrl_rst_n, FREQ_HZ 100000000" *)
    input wire ctrl_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 ctrl_rst_n RST",
       X_INTERFACE_PARAMETER = "XIL_INTERFACENAME ctrl_rst_n, POLARITY ACTIVE_LOW" *)
    input wire ctrl_rst_n,
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 core_clk CLK",
       X_INTERFACE_PARAMETER = "XIL_INTERFACENAME core_clk, ASSOCIATED_BUSIF M_AXI, ASSOCIATED_RESET core_rst_n, FREQ_HZ 200000000" *)
    input wire core_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 core_rst_n RST",
       X_INTERFACE_PARAMETER = "XIL_INTERFACENAME core_rst_n, POLARITY ACTIVE_LOW" *)
    input wire core_rst_n,
    (* X_INTERFACE_INFO = "xilinx.com:signal:interrupt:1.0 irq INTERRUPT",
       X_INTERFACE_PARAMETER = "XIL_INTERFACENAME irq, SENSITIVITY LEVEL_HIGH" *)
    output wire irq,
    input wire kernel_irq,
    input wire [6:0] dma_idle,
    input wire [6:0] dma_error,
    input wire [6:0] dma_unknown,
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME S_AXI, PROTOCOL AXI4LITE, DATA_WIDTH 32, ADDR_WIDTH 16" *)
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWADDR" *)
    input wire [15:0] s_axi_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWVALID" *)
    input wire s_axi_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWREADY" *)
    output logic s_axi_awready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WDATA" *)
    input wire [31:0] s_axi_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WSTRB" *)
    input wire [3:0] s_axi_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WVALID" *)
    input wire s_axi_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WREADY" *)
    output logic s_axi_wready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BRESP" *)
    output logic [1:0] s_axi_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BVALID" *)
    output logic s_axi_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BREADY" *)
    input wire s_axi_bready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARADDR" *)
    input wire [15:0] s_axi_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARVALID" *)
    input wire s_axi_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARREADY" *)
    output logic s_axi_arready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RDATA" *)
    output logic [31:0] s_axi_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RRESP" *)
    output logic [1:0] s_axi_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RVALID" *)
    output logic s_axi_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RREADY" *)
    input wire s_axi_rready,
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME M_AXI, PROTOCOL AXI4LITE, DATA_WIDTH 32, ADDR_WIDTH 8" *)
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWADDR" *)
    output logic [7:0] m_axi_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWVALID" *)
    output logic m_axi_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWREADY" *)
    input wire m_axi_awready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WDATA" *)
    output logic [31:0] m_axi_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WSTRB" *)
    output logic [3:0] m_axi_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WVALID" *)
    output logic m_axi_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WREADY" *)
    input wire m_axi_wready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BRESP" *)
    input wire [1:0] m_axi_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BVALID" *)
    input wire m_axi_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BREADY" *)
    output logic m_axi_bready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARADDR" *)
    output logic [7:0] m_axi_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARVALID" *)
    output logic m_axi_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARREADY" *)
    input wire m_axi_arready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RDATA" *)
    input wire [31:0] m_axi_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RRESP" *)
    input wire [1:0] m_axi_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RVALID" *)
    input wire m_axi_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RREADY" *)
    output logic m_axi_rready
);
    localparam logic [31:0] IDENT = 32'h53414e4d;
    localparam logic [31:0] ABI = 32'd1;
    localparam logic [31:0] CONTROL_FAULT = -32'sd5;
    localparam logic [31:0] CORE_LOST = -32'sd19;
    localparam logic [31:0] CANCELLED = -32'sd125;
    localparam logic [31:0] BAD_RANGE = -32'sd22;

    localparam int NUM_ARGS = 21;
    function automatic logic [7:0] arg_address(input logic [4:0] index);
        case (index)
             0: arg_address = 'h18;  1: arg_address = 'h1c;
             2: arg_address = 'h24;  3: arg_address = 'h28;
             4: arg_address = 'h30;  5: arg_address = 'h34;
             6: arg_address = 'h3c;  7: arg_address = 'h40;
             8: arg_address = 'h48;  9: arg_address = 'h4c;
            10: arg_address = 'h54; 11: arg_address = 'h58;
            12: arg_address = 'h60; 13: arg_address = 'h64;
            14: arg_address = 'h6c; 15: arg_address = 'h70;
            16: arg_address = 'h78; 17: arg_address = 'h7c;
            18: arg_address = 'h84; 19: arg_address = 'h8c;
            20: arg_address = 'h94;
            default: arg_address = 'hff;
        endcase
    endfunction

    logic [31:0] shadow [NUM_ARGS];
    logic aw_saved, w_saved;
    logic [15:0] aw_address;
    logic [31:0] write_data;
    logic [3:0] write_strb;
    logic [31:0] active_seq, done_seq, result;
    logic outstanding, completed, drained, fault, ownership_unknown;
    logic irq_enable, request_token;
    logic completion_token, core_ready;
    logic [31:0] completion_result;
    logic completion_drained;

    // A core reset clears alive before the clock returns. The core handshake
    // discards the old request token before presenting itself as ready again.
    wire local_live_reset_n = ctrl_rst_n & core_rst_n;
    (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *) logic [1:0] core_live_sync;
    (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *) logic [1:0] completion_sync;
    always_ff @(posedge ctrl_clk or negedge local_live_reset_n)
        if (!local_live_reset_n) core_live_sync <= '0;
        else core_live_sync <= {core_live_sync[0], core_ready};

    always_ff @(posedge ctrl_clk) begin
        if (!ctrl_rst_n) completion_sync <= 0;
        else completion_sync <= {completion_sync[0], completion_token};
    end

    wire can_start = core_live_sync[1] && !outstanding && !completed && !fault;
    wire [31:0] status_word = {26'b0, ownership_unknown, fault, drained,
                               completed, outstanding, can_start};
    // High pointer halves are not forwarded by the inner 32-bit register
    // bank. Reject them here. The kernel checks all three complete spans
    // against the low-DDR aperture and each other before the first command.
    wire ctc_request = shadow[20] == 32'h43544301;
    logic args_valid;
    always_comb begin
        args_valid = shadow[18] >= 1 && shadow[18] <= 192 &&
                     shadow[19] <= shadow[18] &&
                     (shadow[20] == 512 || shadow[20] == 560);
        for (int i = 0; i < 18; i += 2)
            args_valid = args_valid && shadow[i+1] == 0 &&
                         shadow[i][31:30] == 0 && shadow[i][1:0] == 0;
        args_valid = args_valid && shadow[4][3:2] == 0;
        if (ctc_request) begin
            args_valid = shadow[18] >= 1 && shadow[18] <= 192 &&
                         shadow[19] >= 1 && shadow[19] <= 25055 &&
                         !shadow[6][31] && shadow[6][30:23] != 0 &&
                         shadow[6][30:23] != 8'hff && shadow[8][31:16] == 0;
            for (int i = 0; i < 6; i += 2)
                args_valid = args_valid && shadow[i][31:30] == 0 && shadow[i][3:0] == 0;
            for (int i = 1; i < 18; i += 2)
                args_valid = args_valid && shadow[i] == 0;
            for (int i = 10; i < 18; i += 2)
                args_valid = args_valid && shadow[i] == 0;
        end
    end

    assign irq = irq_enable && completed;
    assign s_axi_awready = ctrl_rst_n && !aw_saved && !s_axi_bvalid;
    assign s_axi_wready = ctrl_rst_n && !w_saved && !s_axi_bvalid;
    assign s_axi_arready = ctrl_rst_n && !s_axi_rvalid;
    // A rejected sequence does not reach the kernel and is observable via the
    // local status/sequence registers without provoking a PS external abort.
    assign s_axi_bresp = 2'b00;
    assign s_axi_rresp = 2'b00;

    task automatic finish_job(input logic [31:0] value, input logic safe);
        outstanding <= 0;
        completed <= 1;
        drained <= safe;
        done_seq <= active_seq;
        result <= ctc_request && value == 32'd1 ? BAD_RANGE : value;
        if (value != 0 || !safe) fault <= 1;
        if (!safe) ownership_unknown <= 1;
    endtask

    always_ff @(posedge ctrl_clk) begin
        if (!ctrl_rst_n) begin
            aw_saved <= 0; w_saved <= 0;
            s_axi_bvalid <= 0; s_axi_rvalid <= 0; s_axi_rdata <= 0;
            active_seq <= 0; done_seq <= 0; result <= 0;
            outstanding <= 0; completed <= 0; drained <= 0; fault <= 0;
            ownership_unknown <= 0; irq_enable <= 0; request_token <= 0;
            for (int i = 0; i < NUM_ARGS; i++) shadow[i] <= 0;
        end else begin
            if (s_axi_awready && s_axi_awvalid) begin
                aw_address <= s_axi_awaddr;
                aw_saved <= 1;
            end
            if (s_axi_wready && s_axi_wvalid) begin
                write_data <= s_axi_wdata;
                write_strb <= s_axi_wstrb;
                w_saved <= 1;
            end
            if (s_axi_bvalid && s_axi_bready) s_axi_bvalid <= 0;
            if (s_axi_rvalid && s_axi_rready) s_axi_rvalid <= 0;

            if (s_axi_arready && s_axi_arvalid) begin
                s_axi_rvalid <= 1;
                case (s_axi_araddr)
                    'h0100: s_axi_rdata <= IDENT;
                    'h0104: s_axi_rdata <= ABI;
                    'h0134: s_axi_rdata <= 32'h43544301;
                    'h0108: s_axi_rdata <= status_word;
                    'h0110: s_axi_rdata <= done_seq;
                    'h0118: s_axi_rdata <= result;
                    'h011c: s_axi_rdata <= {31'b0, irq_enable};
                    'h0124: s_axi_rdata <= active_seq;
                    'h0128: s_axi_rdata <= BUILD_ID[31:0];
                    'h012c: s_axi_rdata <= BUILD_ID[63:32];
                    'h0130: s_axi_rdata <= BUILD_ID[95:64];
                    default: begin
                        s_axi_rdata <= 0;
                        for (int i = 0; i < NUM_ARGS; i++)
                            if (s_axi_araddr == {8'b0, arg_address(5'(i))})
                                s_axi_rdata <= shadow[i];
                    end
                endcase
            end

            if (aw_saved && w_saved) begin
                aw_saved <= 0; w_saved <= 0; s_axi_bvalid <= 1;
                if (write_strb == 4'hf) begin
                    case (aw_address)
                        'h010c: if (can_start && write_data > active_seq) begin
                            active_seq <= write_data;
                            if (args_valid) begin
                                request_token <= !request_token;
                                outstanding <= 1;
                            end else begin
                                // Rejection is sequenced and provably never enters DMA.
                                completed <= 1;
                                drained <= 1;
                                done_seq <= write_data;
                                result <= BAD_RANGE;
                                fault <= 1;
                            end
                        end
                        'h0114: if (completed && write_data == done_seq) begin
                            completed <= 0;
                            drained <= 0;
                            done_seq <= 0;
                            result <= 0;
                        end
                        'h011c: irq_enable <= write_data[0];
                        default: if (can_start)
                            for (int i = 0; i < NUM_ARGS; i++)
                                if (aw_address == {8'b0, arg_address(5'(i))})
                                    shadow[i] <= write_data;
                    endcase
                end
            end

            if (outstanding) begin
                if (!core_live_sync[1]) finish_job(CORE_LOST, 0);
                else if (completion_sync[1] == request_token)
                    finish_job(completion_result, completion_drained);
                else if (aw_saved && w_saved && write_strb == 4'hf &&
                         aw_address == 'h0120 && write_data == active_seq)
                    finish_job(CANCELLED, 0);
            end
        end
    end

    (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *) logic [1:0] request_sync;
    logic [7:0] core_startup;
    logic current_request;
    logic [31:0] hls_result;
    typedef enum logic [3:0] {
        BOOT, CORE_IDLE, ARGUMENT, ENABLE_GIE, ENABLE_IER, HLS_START, HLS_RUN,
        HLS_RESULT, HLS_ISR, HLS_CLEAR, HLS_IDLE, DRAIN, CORE_FAILED
    } core_state_t;
    core_state_t state;
    logic [4:0] arg_index;
    logic [2:0] idle_cycles;
    localparam int TIMER_WIDTH = $clog2(REGISTER_TIMEOUT_CYCLES + 1);
    logic [TIMER_WIDTH-1:0] register_wait;

    wire reg_write = state inside {ARGUMENT, ENABLE_GIE, ENABLE_IER, HLS_START, HLS_CLEAR};
    wire reg_read = state inside {HLS_RESULT, HLS_ISR, HLS_IDLE};
    logic aw_sent, w_sent, ar_sent, control_poisoned;
    wire control_expired = (reg_write || reg_read) &&
                           register_wait == TIMER_WIDTH'(REGISTER_TIMEOUT_CYCLES-1);
    assign m_axi_awvalid = core_rst_n && reg_write && !aw_sent;
    assign m_axi_wvalid = core_rst_n && reg_write && !w_sent;
    assign m_axi_wstrb = 4'hf;
    assign m_axi_bready = core_rst_n && reg_write && aw_sent && w_sent;
    assign m_axi_arvalid = core_rst_n && reg_read && !ar_sent;
    assign m_axi_rready = core_rst_n && reg_read && ar_sent;
    wire done_write = m_axi_bvalid && m_axi_bready;
    wire done_read = m_axi_rvalid && m_axi_rready;

    always_comb begin
        m_axi_awaddr = 0;
        m_axi_wdata = 1;
        case (state)
            ARGUMENT: begin
                m_axi_awaddr = arg_address(arg_index);
                m_axi_wdata = shadow[arg_index];
            end
            ENABLE_GIE: m_axi_awaddr = 'h04;
            ENABLE_IER: m_axi_awaddr = 'h08;
            HLS_CLEAR: m_axi_awaddr = 'h0c;
            default: m_axi_awaddr = 0;
        endcase
        case (state)
            HLS_RESULT: m_axi_araddr = 'h10;
            HLS_ISR: m_axi_araddr = 'h0c;
            default: m_axi_araddr = 0;
        endcase
    end

    task automatic finish_core(input logic [31:0] value, input logic safe);
        completion_token <= current_request;
        completion_result <= value;
        completion_drained <= safe;
        if (value == 0 && safe) state <= CORE_IDLE;
        else state <= CORE_FAILED;
    endtask

    always_ff @(posedge core_clk) begin
        if (!core_rst_n) begin
            state <= BOOT;
            core_startup <= 0; core_ready <= 0;
            request_sync <= 0; current_request <= 0; completion_token <= 0;
            completion_result <= 0; completion_drained <= 0;
            aw_sent <= 0; w_sent <= 0; ar_sent <= 0; control_poisoned <= 0;
            arg_index <= 0; hls_result <= 0; idle_cycles <= 0; register_wait <= 0;
        end else begin
            request_sync <= {request_sync[0], request_token};
            if (m_axi_awvalid && m_axi_awready) aw_sent <= 1;
            if (m_axi_wvalid && m_axi_wready) w_sent <= 1;
            if (m_axi_arvalid && m_axi_arready) ar_sent <= 1;
            if ((reg_write || reg_read) && !control_poisoned)
                register_wait <= register_wait + 1'b1;
            if (done_write || done_read) begin
                aw_sent <= 0; w_sent <= 0; ar_sent <= 0;
                register_wait <= 0;
            end
            if (control_poisoned) begin
                if (done_write || done_read) state <= CORE_FAILED;
            end else if (control_expired && !done_write && !done_read) begin
                // A partly accepted AXI-Lite command cannot be withdrawn. The
                // local ingress terminates with unknown ownership and no retry;
                // preserve any asserted VALID until reset or handshakes finish.
                completion_result <= CONTROL_FAULT;
                completion_drained <= 0;
                completion_token <= current_request;
                control_poisoned <= 1;
            end else case (state)
                BOOT: begin
                    core_startup <= {core_startup[6:0], 1'b1};
                    if (&core_startup) begin
                        current_request <= request_sync[1];
                        completion_token <= request_sync[1];
                        core_ready <= 1;
                        state <= CORE_IDLE;
                    end
                end
                CORE_IDLE: if (request_sync[1] != current_request) begin
                    current_request <= request_sync[1];
                    arg_index <= 0;
                    hls_result <= 0;
                    idle_cycles <= 0;
                    state <= ARGUMENT;
                end
                ARGUMENT: if (done_write) begin
                    if (m_axi_bresp != 0) finish_core(CONTROL_FAULT, 0);
                    else if (arg_index == 5'(NUM_ARGS-1)) state <= ENABLE_GIE;
                    else arg_index <= arg_index + 1'b1;
                end
                ENABLE_GIE: if (done_write) begin
                    if (m_axi_bresp != 0) finish_core(CONTROL_FAULT, 0);
                    else state <= ENABLE_IER;
                end
                ENABLE_IER: if (done_write) begin
                    if (m_axi_bresp != 0) finish_core(CONTROL_FAULT, 0);
                    else state <= HLS_START;
                end
                HLS_START: if (done_write) begin
                    if (m_axi_bresp != 0) finish_core(CONTROL_FAULT, 0);
                    else state <= HLS_RUN;
                end
                HLS_RUN: if (kernel_irq) state <= HLS_RESULT;
                HLS_RESULT: if (done_read) begin
                    if (m_axi_rresp != 0) finish_core(CONTROL_FAULT, 0);
                    else begin
                        hls_result <= m_axi_rdata;
                        state <= HLS_ISR;
                    end
                end
                HLS_ISR: if (done_read) begin
                    if (m_axi_rresp != 0 || !m_axi_rdata[0]) finish_core(CONTROL_FAULT, 0);
                    else state <= HLS_CLEAR;
                end
                HLS_CLEAR: if (done_write) begin
                    if (m_axi_bresp != 0) finish_core(CONTROL_FAULT, 0);
                    else state <= HLS_IDLE;
                end
                HLS_IDLE: if (done_read) begin
                    if (m_axi_rresp != 0 || m_axi_rdata[0] || m_axi_rdata[7])
                        finish_core(CONTROL_FAULT, 0);
                    else if (m_axi_rdata[2]) state <= DRAIN;
                end
                DRAIN: begin
                    // Confirm response retirement and stable idle after HLS
                    // completion. The passive monitor also observes AXI errors.
                    if (|dma_unknown) finish_core(CONTROL_FAULT, 0);
                    else if (!(&dma_idle) || kernel_irq) idle_cycles <= 0;
                    else if (&idle_cycles) finish_core((|dma_error) ? CONTROL_FAULT : hls_result, 1);
                    else idle_cycles <= idle_cycles + 1'b1;
                end
                CORE_FAILED: ;
                default: state <= CORE_FAILED;
            endcase
        end
    end
endmodule
