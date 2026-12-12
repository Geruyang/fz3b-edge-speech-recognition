`timescale 1ns/1ps
// Expanded from kernel_pins.py. The signed build checks both files.
(* keep_hierarchy = "yes" *)
module sanm_native_kernel #(parameter int VARIANT = 0) (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 ap_clk CLK", X_INTERFACE_PARAMETER = "XIL_INTERFACENAME ap_clk, ASSOCIATED_BUSIF s_axi_control:m_axi_activations:m_axi_weights:m_axi_parameters:m_axi_workspace:m_axi_filter_work:m_axi_packed_r:m_axi_accumulator, ASSOCIATED_RESET ap_rst_n, FREQ_HZ 200000000" *)
    input logic ap_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 ap_rst_n RST", X_INTERFACE_PARAMETER = "XIL_INTERFACENAME ap_rst_n, POLARITY ACTIVE_LOW" *)
    input logic ap_rst_n,
    (* X_INTERFACE_INFO = "xilinx.com:signal:interrupt:1.0 interrupt INTERRUPT", X_INTERFACE_PARAMETER = "XIL_INTERFACENAME interrupt, SENSITIVITY LEVEL_HIGH" *)
    output logic interrupt,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control AWADDR", X_INTERFACE_PARAMETER = "XIL_INTERFACENAME s_axi_control, PROTOCOL AXI4LITE, ADDR_WIDTH 8, DATA_WIDTH 32, READ_WRITE_MODE READ_WRITE" *)
    input logic [7:0] s_axi_control_AWADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control AWVALID" *)
    input logic s_axi_control_AWVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control AWREADY" *)
    output logic s_axi_control_AWREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control WDATA" *)
    input logic [31:0] s_axi_control_WDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control WSTRB" *)
    input logic [3:0] s_axi_control_WSTRB,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control WVALID" *)
    input logic s_axi_control_WVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control WREADY" *)
    output logic s_axi_control_WREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control BRESP" *)
    output logic [1:0] s_axi_control_BRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control BVALID" *)
    output logic s_axi_control_BVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control BREADY" *)
    input logic s_axi_control_BREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control ARADDR" *)
    input logic [7:0] s_axi_control_ARADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control ARVALID" *)
    input logic s_axi_control_ARVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control ARREADY" *)
    output logic s_axi_control_ARREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control RDATA" *)
    output logic [31:0] s_axi_control_RDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control RRESP" *)
    output logic [1:0] s_axi_control_RRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control RVALID" *)
    output logic s_axi_control_RVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control RREADY" *)
    input logic s_axi_control_RREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations ARADDR", X_INTERFACE_PARAMETER = "XIL_INTERFACENAME m_axi_activations, PROTOCOL AXI4, ADDR_WIDTH 32, DATA_WIDTH 128, READ_WRITE_MODE READ_WRITE, ID_WIDTH 0, MAX_BURST_LENGTH 64, NUM_READ_OUTSTANDING 4, NUM_WRITE_OUTSTANDING 4" *)
    output logic [31:0] m_axi_activations_ARADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations ARLEN" *)
    output logic [7:0] m_axi_activations_ARLEN,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations ARSIZE" *)
    output logic [2:0] m_axi_activations_ARSIZE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations ARBURST" *)
    output logic [1:0] m_axi_activations_ARBURST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations ARLOCK" *)
    output logic m_axi_activations_ARLOCK,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations ARCACHE" *)
    output logic [3:0] m_axi_activations_ARCACHE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations ARPROT" *)
    output logic [2:0] m_axi_activations_ARPROT,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations ARQOS" *)
    output logic [3:0] m_axi_activations_ARQOS,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations ARVALID" *)
    output logic m_axi_activations_ARVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations ARREADY" *)
    input logic m_axi_activations_ARREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations RDATA" *)
    input logic [127:0] m_axi_activations_RDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations RLAST" *)
    input logic m_axi_activations_RLAST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations RRESP" *)
    input logic [1:0] m_axi_activations_RRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations RVALID" *)
    input logic m_axi_activations_RVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations RREADY" *)
    output logic m_axi_activations_RREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations AWADDR" *)
    output logic [31:0] m_axi_activations_AWADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations AWLEN" *)
    output logic [7:0] m_axi_activations_AWLEN,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations AWSIZE" *)
    output logic [2:0] m_axi_activations_AWSIZE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations AWBURST" *)
    output logic [1:0] m_axi_activations_AWBURST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations AWLOCK" *)
    output logic m_axi_activations_AWLOCK,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations AWCACHE" *)
    output logic [3:0] m_axi_activations_AWCACHE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations AWPROT" *)
    output logic [2:0] m_axi_activations_AWPROT,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations AWQOS" *)
    output logic [3:0] m_axi_activations_AWQOS,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations AWVALID" *)
    output logic m_axi_activations_AWVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations AWREADY" *)
    input logic m_axi_activations_AWREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations WDATA" *)
    output logic [127:0] m_axi_activations_WDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations WSTRB" *)
    output logic [15:0] m_axi_activations_WSTRB,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations WLAST" *)
    output logic m_axi_activations_WLAST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations WVALID" *)
    output logic m_axi_activations_WVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations WREADY" *)
    input logic m_axi_activations_WREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations BRESP" *)
    input logic [1:0] m_axi_activations_BRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations BVALID" *)
    input logic m_axi_activations_BVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_activations BREADY" *)
    output logic m_axi_activations_BREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights ARADDR", X_INTERFACE_PARAMETER = "XIL_INTERFACENAME m_axi_weights, PROTOCOL AXI4, ADDR_WIDTH 32, DATA_WIDTH 128, READ_WRITE_MODE READ_ONLY, ID_WIDTH 0, MAX_BURST_LENGTH 64, NUM_READ_OUTSTANDING 4" *)
    output logic [31:0] m_axi_weights_ARADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights ARLEN" *)
    output logic [7:0] m_axi_weights_ARLEN,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights ARSIZE" *)
    output logic [2:0] m_axi_weights_ARSIZE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights ARBURST" *)
    output logic [1:0] m_axi_weights_ARBURST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights ARLOCK" *)
    output logic m_axi_weights_ARLOCK,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights ARCACHE" *)
    output logic [3:0] m_axi_weights_ARCACHE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights ARPROT" *)
    output logic [2:0] m_axi_weights_ARPROT,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights ARQOS" *)
    output logic [3:0] m_axi_weights_ARQOS,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights ARVALID" *)
    output logic m_axi_weights_ARVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights ARREADY" *)
    input logic m_axi_weights_ARREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights RDATA" *)
    input logic [127:0] m_axi_weights_RDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights RLAST" *)
    input logic m_axi_weights_RLAST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights RRESP" *)
    input logic [1:0] m_axi_weights_RRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights RVALID" *)
    input logic m_axi_weights_RVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_weights RREADY" *)
    output logic m_axi_weights_RREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters ARADDR", X_INTERFACE_PARAMETER = "XIL_INTERFACENAME m_axi_parameters, PROTOCOL AXI4, ADDR_WIDTH 32, DATA_WIDTH 32, READ_WRITE_MODE READ_ONLY, ID_WIDTH 0, MAX_BURST_LENGTH 64, NUM_READ_OUTSTANDING 4" *)
    output logic [31:0] m_axi_parameters_ARADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters ARLEN" *)
    output logic [7:0] m_axi_parameters_ARLEN,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters ARSIZE" *)
    output logic [2:0] m_axi_parameters_ARSIZE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters ARBURST" *)
    output logic [1:0] m_axi_parameters_ARBURST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters ARLOCK" *)
    output logic m_axi_parameters_ARLOCK,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters ARCACHE" *)
    output logic [3:0] m_axi_parameters_ARCACHE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters ARPROT" *)
    output logic [2:0] m_axi_parameters_ARPROT,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters ARQOS" *)
    output logic [3:0] m_axi_parameters_ARQOS,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters ARVALID" *)
    output logic m_axi_parameters_ARVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters ARREADY" *)
    input logic m_axi_parameters_ARREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters RDATA" *)
    input logic [31:0] m_axi_parameters_RDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters RLAST" *)
    input logic m_axi_parameters_RLAST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters RRESP" *)
    input logic [1:0] m_axi_parameters_RRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters RVALID" *)
    input logic m_axi_parameters_RVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_parameters RREADY" *)
    output logic m_axi_parameters_RREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace ARADDR", X_INTERFACE_PARAMETER = "XIL_INTERFACENAME m_axi_workspace, PROTOCOL AXI4, ADDR_WIDTH 32, DATA_WIDTH 32, READ_WRITE_MODE READ_WRITE, ID_WIDTH 0, MAX_BURST_LENGTH 64, NUM_READ_OUTSTANDING 4, NUM_WRITE_OUTSTANDING 4" *)
    output logic [31:0] m_axi_workspace_ARADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace ARLEN" *)
    output logic [7:0] m_axi_workspace_ARLEN,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace ARSIZE" *)
    output logic [2:0] m_axi_workspace_ARSIZE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace ARBURST" *)
    output logic [1:0] m_axi_workspace_ARBURST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace ARLOCK" *)
    output logic m_axi_workspace_ARLOCK,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace ARCACHE" *)
    output logic [3:0] m_axi_workspace_ARCACHE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace ARPROT" *)
    output logic [2:0] m_axi_workspace_ARPROT,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace ARQOS" *)
    output logic [3:0] m_axi_workspace_ARQOS,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace ARVALID" *)
    output logic m_axi_workspace_ARVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace ARREADY" *)
    input logic m_axi_workspace_ARREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace RDATA" *)
    input logic [31:0] m_axi_workspace_RDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace RLAST" *)
    input logic m_axi_workspace_RLAST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace RRESP" *)
    input logic [1:0] m_axi_workspace_RRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace RVALID" *)
    input logic m_axi_workspace_RVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace RREADY" *)
    output logic m_axi_workspace_RREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace AWADDR" *)
    output logic [31:0] m_axi_workspace_AWADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace AWLEN" *)
    output logic [7:0] m_axi_workspace_AWLEN,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace AWSIZE" *)
    output logic [2:0] m_axi_workspace_AWSIZE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace AWBURST" *)
    output logic [1:0] m_axi_workspace_AWBURST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace AWLOCK" *)
    output logic m_axi_workspace_AWLOCK,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace AWCACHE" *)
    output logic [3:0] m_axi_workspace_AWCACHE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace AWPROT" *)
    output logic [2:0] m_axi_workspace_AWPROT,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace AWQOS" *)
    output logic [3:0] m_axi_workspace_AWQOS,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace AWVALID" *)
    output logic m_axi_workspace_AWVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace AWREADY" *)
    input logic m_axi_workspace_AWREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace WDATA" *)
    output logic [31:0] m_axi_workspace_WDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace WSTRB" *)
    output logic [3:0] m_axi_workspace_WSTRB,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace WLAST" *)
    output logic m_axi_workspace_WLAST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace WVALID" *)
    output logic m_axi_workspace_WVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace WREADY" *)
    input logic m_axi_workspace_WREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace BRESP" *)
    input logic [1:0] m_axi_workspace_BRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace BVALID" *)
    input logic m_axi_workspace_BVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_workspace BREADY" *)
    output logic m_axi_workspace_BREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work ARADDR", X_INTERFACE_PARAMETER = "XIL_INTERFACENAME m_axi_filter_work, PROTOCOL AXI4, ADDR_WIDTH 32, DATA_WIDTH 128, READ_WRITE_MODE READ_WRITE, ID_WIDTH 0, MAX_BURST_LENGTH 64, NUM_READ_OUTSTANDING 4, NUM_WRITE_OUTSTANDING 4" *)
    output logic [31:0] m_axi_filter_work_ARADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work ARLEN" *)
    output logic [7:0] m_axi_filter_work_ARLEN,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work ARSIZE" *)
    output logic [2:0] m_axi_filter_work_ARSIZE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work ARBURST" *)
    output logic [1:0] m_axi_filter_work_ARBURST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work ARLOCK" *)
    output logic m_axi_filter_work_ARLOCK,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work ARCACHE" *)
    output logic [3:0] m_axi_filter_work_ARCACHE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work ARPROT" *)
    output logic [2:0] m_axi_filter_work_ARPROT,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work ARQOS" *)
    output logic [3:0] m_axi_filter_work_ARQOS,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work ARVALID" *)
    output logic m_axi_filter_work_ARVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work ARREADY" *)
    input logic m_axi_filter_work_ARREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work RDATA" *)
    input logic [127:0] m_axi_filter_work_RDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work RLAST" *)
    input logic m_axi_filter_work_RLAST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work RRESP" *)
    input logic [1:0] m_axi_filter_work_RRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work RVALID" *)
    input logic m_axi_filter_work_RVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work RREADY" *)
    output logic m_axi_filter_work_RREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work AWADDR" *)
    output logic [31:0] m_axi_filter_work_AWADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work AWLEN" *)
    output logic [7:0] m_axi_filter_work_AWLEN,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work AWSIZE" *)
    output logic [2:0] m_axi_filter_work_AWSIZE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work AWBURST" *)
    output logic [1:0] m_axi_filter_work_AWBURST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work AWLOCK" *)
    output logic m_axi_filter_work_AWLOCK,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work AWCACHE" *)
    output logic [3:0] m_axi_filter_work_AWCACHE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work AWPROT" *)
    output logic [2:0] m_axi_filter_work_AWPROT,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work AWQOS" *)
    output logic [3:0] m_axi_filter_work_AWQOS,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work AWVALID" *)
    output logic m_axi_filter_work_AWVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work AWREADY" *)
    input logic m_axi_filter_work_AWREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work WDATA" *)
    output logic [127:0] m_axi_filter_work_WDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work WSTRB" *)
    output logic [15:0] m_axi_filter_work_WSTRB,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work WLAST" *)
    output logic m_axi_filter_work_WLAST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work WVALID" *)
    output logic m_axi_filter_work_WVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work WREADY" *)
    input logic m_axi_filter_work_WREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work BRESP" *)
    input logic [1:0] m_axi_filter_work_BRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work BVALID" *)
    input logic m_axi_filter_work_BVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_filter_work BREADY" *)
    output logic m_axi_filter_work_BREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r ARADDR", X_INTERFACE_PARAMETER = "XIL_INTERFACENAME m_axi_packed_r, PROTOCOL AXI4, ADDR_WIDTH 32, DATA_WIDTH 128, READ_WRITE_MODE READ_WRITE, ID_WIDTH 0, MAX_BURST_LENGTH 64, NUM_READ_OUTSTANDING 4, NUM_WRITE_OUTSTANDING 4" *)
    output logic [31:0] m_axi_packed_r_ARADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r ARLEN" *)
    output logic [7:0] m_axi_packed_r_ARLEN,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r ARSIZE" *)
    output logic [2:0] m_axi_packed_r_ARSIZE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r ARBURST" *)
    output logic [1:0] m_axi_packed_r_ARBURST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r ARLOCK" *)
    output logic m_axi_packed_r_ARLOCK,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r ARCACHE" *)
    output logic [3:0] m_axi_packed_r_ARCACHE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r ARPROT" *)
    output logic [2:0] m_axi_packed_r_ARPROT,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r ARQOS" *)
    output logic [3:0] m_axi_packed_r_ARQOS,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r ARVALID" *)
    output logic m_axi_packed_r_ARVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r ARREADY" *)
    input logic m_axi_packed_r_ARREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r RDATA" *)
    input logic [127:0] m_axi_packed_r_RDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r RLAST" *)
    input logic m_axi_packed_r_RLAST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r RRESP" *)
    input logic [1:0] m_axi_packed_r_RRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r RVALID" *)
    input logic m_axi_packed_r_RVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r RREADY" *)
    output logic m_axi_packed_r_RREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r AWADDR" *)
    output logic [31:0] m_axi_packed_r_AWADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r AWLEN" *)
    output logic [7:0] m_axi_packed_r_AWLEN,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r AWSIZE" *)
    output logic [2:0] m_axi_packed_r_AWSIZE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r AWBURST" *)
    output logic [1:0] m_axi_packed_r_AWBURST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r AWLOCK" *)
    output logic m_axi_packed_r_AWLOCK,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r AWCACHE" *)
    output logic [3:0] m_axi_packed_r_AWCACHE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r AWPROT" *)
    output logic [2:0] m_axi_packed_r_AWPROT,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r AWQOS" *)
    output logic [3:0] m_axi_packed_r_AWQOS,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r AWVALID" *)
    output logic m_axi_packed_r_AWVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r AWREADY" *)
    input logic m_axi_packed_r_AWREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r WDATA" *)
    output logic [127:0] m_axi_packed_r_WDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r WSTRB" *)
    output logic [15:0] m_axi_packed_r_WSTRB,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r WLAST" *)
    output logic m_axi_packed_r_WLAST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r WVALID" *)
    output logic m_axi_packed_r_WVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r WREADY" *)
    input logic m_axi_packed_r_WREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r BRESP" *)
    input logic [1:0] m_axi_packed_r_BRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r BVALID" *)
    input logic m_axi_packed_r_BVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_packed_r BREADY" *)
    output logic m_axi_packed_r_BREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator ARADDR", X_INTERFACE_PARAMETER = "XIL_INTERFACENAME m_axi_accumulator, PROTOCOL AXI4, ADDR_WIDTH 32, DATA_WIDTH 128, READ_WRITE_MODE READ_WRITE, ID_WIDTH 0, MAX_BURST_LENGTH 64, NUM_READ_OUTSTANDING 4, NUM_WRITE_OUTSTANDING 4" *)
    output logic [31:0] m_axi_accumulator_ARADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator ARLEN" *)
    output logic [7:0] m_axi_accumulator_ARLEN,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator ARSIZE" *)
    output logic [2:0] m_axi_accumulator_ARSIZE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator ARBURST" *)
    output logic [1:0] m_axi_accumulator_ARBURST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator ARLOCK" *)
    output logic m_axi_accumulator_ARLOCK,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator ARCACHE" *)
    output logic [3:0] m_axi_accumulator_ARCACHE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator ARPROT" *)
    output logic [2:0] m_axi_accumulator_ARPROT,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator ARQOS" *)
    output logic [3:0] m_axi_accumulator_ARQOS,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator ARVALID" *)
    output logic m_axi_accumulator_ARVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator ARREADY" *)
    input logic m_axi_accumulator_ARREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator RDATA" *)
    input logic [127:0] m_axi_accumulator_RDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator RLAST" *)
    input logic m_axi_accumulator_RLAST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator RRESP" *)
    input logic [1:0] m_axi_accumulator_RRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator RVALID" *)
    input logic m_axi_accumulator_RVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator RREADY" *)
    output logic m_axi_accumulator_RREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator AWADDR" *)
    output logic [31:0] m_axi_accumulator_AWADDR,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator AWLEN" *)
    output logic [7:0] m_axi_accumulator_AWLEN,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator AWSIZE" *)
    output logic [2:0] m_axi_accumulator_AWSIZE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator AWBURST" *)
    output logic [1:0] m_axi_accumulator_AWBURST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator AWLOCK" *)
    output logic m_axi_accumulator_AWLOCK,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator AWCACHE" *)
    output logic [3:0] m_axi_accumulator_AWCACHE,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator AWPROT" *)
    output logic [2:0] m_axi_accumulator_AWPROT,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator AWQOS" *)
    output logic [3:0] m_axi_accumulator_AWQOS,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator AWVALID" *)
    output logic m_axi_accumulator_AWVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator AWREADY" *)
    input logic m_axi_accumulator_AWREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator WDATA" *)
    output logic [127:0] m_axi_accumulator_WDATA,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator WSTRB" *)
    output logic [15:0] m_axi_accumulator_WSTRB,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator WLAST" *)
    output logic m_axi_accumulator_WLAST,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator WVALID" *)
    output logic m_axi_accumulator_WVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator WREADY" *)
    input logic m_axi_accumulator_WREADY,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator BRESP" *)
    input logic [1:0] m_axi_accumulator_BRESP,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator BVALID" *)
    input logic m_axi_accumulator_BVALID,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi_accumulator BREADY" *)
    output logic m_axi_accumulator_BREADY
);
    logic start_valid;
    logic start_ready;
    logic [11:0][31:0] args;
    logic finish_valid;
    logic [31:0] finish_status, engine_status, first_fault_record;
    logic [3:0] fault_phase;
    logic [5:0] fault_actors;
    logic [6:0][1:0] read_response, write_response;
    logic [6:0] rd_cmd_valid;
    logic [6:0] rd_cmd_ready;
    logic [6:0][31:0] rd_addr;
    logic [6:0][15:0] rd_beats;
    logic [6:0] rd_valid;
    logic [6:0] rd_ready;
    logic [6:0][127:0] rd_data;
    logic [6:0] rd_last;
    logic [6:0] rd_error;
    logic [6:0] rd_done_valid;
    logic [6:0] rd_done_ready;
    logic [6:0] rd_done_error;
    logic [6:0] wr_cmd_valid;
    logic [6:0] wr_cmd_ready;
    logic [6:0][31:0] wr_addr;
    logic [6:0][15:0] wr_beats;
    logic [1:0] wr_row_mode;
    logic wr_row_abort;
    logic [6:0] wr_valid;
    logic [6:0] wr_ready;
    logic [6:0][127:0] wr_data;
    logic [6:0][15:0] wr_strb;
    logic [6:0] wr_last;
    logic [6:0] wr_done_valid;
    logic [6:0] wr_done_ready;
    logic [6:0] wr_done_error;
    sanm_native_control control (
        .clk(ap_clk),
        .rst_n(ap_rst_n),
        .interrupt,
        .start_valid,
        .start_ready,
        .args,
        .finish_valid,
        .finish_status,
        .s_axi_awaddr(s_axi_control_AWADDR),
        .s_axi_awvalid(s_axi_control_AWVALID),
        .s_axi_awready(s_axi_control_AWREADY),
        .s_axi_wdata(s_axi_control_WDATA),
        .s_axi_wstrb(s_axi_control_WSTRB),
        .s_axi_wvalid(s_axi_control_WVALID),
        .s_axi_wready(s_axi_control_WREADY),
        .s_axi_bresp(s_axi_control_BRESP),
        .s_axi_bvalid(s_axi_control_BVALID),
        .s_axi_bready(s_axi_control_BREADY),
        .s_axi_araddr(s_axi_control_ARADDR),
        .s_axi_arvalid(s_axi_control_ARVALID),
        .s_axi_arready(s_axi_control_ARREADY),
        .s_axi_rdata(s_axi_control_RDATA),
        .s_axi_rresp(s_axi_control_RRESP),
        .s_axi_rvalid(s_axi_control_RVALID),
        .s_axi_rready(s_axi_control_RREADY)
    );
    sanm_native_engine #(.VARIANT(VARIANT)) engine (
        .clk(ap_clk),
        .rst_n(ap_rst_n),
        .start_valid,
        .start_ready,
        .args,
        .finish_valid,
        .finish_status(engine_status),
        .fault_phase,
        .fault_actors,
        .rd_cmd_valid,
        .rd_cmd_ready,
        .rd_addr,
        .rd_beats,
        .rd_valid,
        .rd_ready,
        .rd_data,
        .rd_last,
        .rd_error,
        .rd_done_valid,
        .rd_done_ready,
        .rd_done_error,
        .wr_cmd_valid,
        .wr_cmd_ready,
        .wr_addr,
        .wr_beats,
        .wr_row_mode,
        .wr_row_abort,
        .wr_valid,
        .wr_ready,
        .wr_data,
        .wr_strb,
        .wr_last,
        .wr_done_valid,
        .wr_done_ready,
        .wr_done_error
    );
    assign m_axi_activations_ARSIZE = 3'd4;
    assign m_axi_activations_ARBURST = 2'b01;
    assign m_axi_activations_ARLOCK = 1'b0;
    assign m_axi_activations_ARCACHE = 4'b0011;
    assign m_axi_activations_ARPROT = 3'b000;
    assign m_axi_activations_ARQOS = 4'b0000;
    assign m_axi_activations_AWSIZE = 3'd4;
    assign m_axi_activations_AWBURST = 2'b01;
    assign m_axi_activations_AWLOCK = 1'b0;
    assign m_axi_activations_AWCACHE = 4'b0011;
    assign m_axi_activations_AWPROT = 3'b000;
    assign m_axi_activations_AWQOS = 4'b0000;
    sanm_native_axi_port #(.DATA_BITS(128), .READ_ONLY(1'b0)) port_activations (
        .clk(ap_clk),
        .rst_n(ap_rst_n),
        .rd_cmd_valid(rd_cmd_valid[0]),
        .rd_cmd_ready(rd_cmd_ready[0]),
        .rd_addr(rd_addr[0]),
        .rd_beats(rd_beats[0]),
        .rd_valid(rd_valid[0]),
        .rd_ready(rd_ready[0]),
        .rd_data(rd_data[0]),
        .rd_last(rd_last[0]),
        .rd_error(rd_error[0]),
        .rd_done_valid(rd_done_valid[0]),
        .rd_done_ready(rd_done_ready[0]),
        .rd_done_error(rd_done_error[0]),
        .wr_cmd_valid(wr_cmd_valid[0]),
        .wr_cmd_ready(wr_cmd_ready[0]),
        .wr_addr(wr_addr[0]),
        .wr_beats(wr_beats[0]),
        .wr_valid(wr_valid[0]),
        .wr_ready(wr_ready[0]),
        .wr_data(wr_data[0]),
        .wr_strb(wr_strb[0]),
        .wr_last(wr_last[0]),
        .wr_done_valid(wr_done_valid[0]),
        .wr_done_ready(wr_done_ready[0]),
        .wr_done_error(wr_done_error[0]),
        .araddr(m_axi_activations_ARADDR),
        .arlen(m_axi_activations_ARLEN),
        .arvalid(m_axi_activations_ARVALID),
        .arready(m_axi_activations_ARREADY),
        .rdata(m_axi_activations_RDATA),
        .rlast(m_axi_activations_RLAST),
        .rresp(m_axi_activations_RRESP),
        .rvalid(m_axi_activations_RVALID),
        .rready(m_axi_activations_RREADY),
        .awaddr(m_axi_activations_AWADDR),
        .awlen(m_axi_activations_AWLEN),
        .awvalid(m_axi_activations_AWVALID),
        .awready(m_axi_activations_AWREADY),
        .wdata(m_axi_activations_WDATA),
        .wstrb(m_axi_activations_WSTRB),
        .wlast(m_axi_activations_WLAST),
        .wvalid(m_axi_activations_WVALID),
        .wready(m_axi_activations_WREADY),
        .bresp(m_axi_activations_BRESP),
        .bvalid(m_axi_activations_BVALID),
        .bready(m_axi_activations_BREADY)
    );
    assign m_axi_weights_ARSIZE = 3'd4;
    assign m_axi_weights_ARBURST = 2'b01;
    assign m_axi_weights_ARLOCK = 1'b0;
    assign m_axi_weights_ARCACHE = 4'b0011;
    assign m_axi_weights_ARPROT = 3'b000;
    assign m_axi_weights_ARQOS = 4'b0000;
    sanm_native_axi_port #(.DATA_BITS(128), .READ_ONLY(1'b1)) port_weights (
        .clk(ap_clk),
        .rst_n(ap_rst_n),
        .rd_cmd_valid(rd_cmd_valid[1]),
        .rd_cmd_ready(rd_cmd_ready[1]),
        .rd_addr(rd_addr[1]),
        .rd_beats(rd_beats[1]),
        .rd_valid(rd_valid[1]),
        .rd_ready(rd_ready[1]),
        .rd_data(rd_data[1]),
        .rd_last(rd_last[1]),
        .rd_error(rd_error[1]),
        .rd_done_valid(rd_done_valid[1]),
        .rd_done_ready(rd_done_ready[1]),
        .rd_done_error(rd_done_error[1]),
        .wr_cmd_valid(wr_cmd_valid[1]),
        .wr_cmd_ready(wr_cmd_ready[1]),
        .wr_addr(wr_addr[1]),
        .wr_beats(wr_beats[1]),
        .wr_valid(wr_valid[1]),
        .wr_ready(wr_ready[1]),
        .wr_data(wr_data[1]),
        .wr_strb(wr_strb[1]),
        .wr_last(wr_last[1]),
        .wr_done_valid(wr_done_valid[1]),
        .wr_done_ready(wr_done_ready[1]),
        .wr_done_error(wr_done_error[1]),
        .araddr(m_axi_weights_ARADDR),
        .arlen(m_axi_weights_ARLEN),
        .arvalid(m_axi_weights_ARVALID),
        .arready(m_axi_weights_ARREADY),
        .rdata(m_axi_weights_RDATA),
        .rlast(m_axi_weights_RLAST),
        .rresp(m_axi_weights_RRESP),
        .rvalid(m_axi_weights_RVALID),
        .rready(m_axi_weights_RREADY),
        .awaddr(),
        .awlen(),
        .awvalid(),
        .awready('0),
        .wdata(),
        .wstrb(),
        .wlast(),
        .wvalid(),
        .wready('0),
        .bresp('0),
        .bvalid('0),
        .bready()
    );
    assign rd_data[2][127:32] = '0;
    assign m_axi_parameters_ARSIZE = 3'd2;
    assign m_axi_parameters_ARBURST = 2'b01;
    assign m_axi_parameters_ARLOCK = 1'b0;
    assign m_axi_parameters_ARCACHE = 4'b0011;
    assign m_axi_parameters_ARPROT = 3'b000;
    assign m_axi_parameters_ARQOS = 4'b0000;
    sanm_native_axi_port #(.DATA_BITS(32), .READ_ONLY(1'b1)) port_parameters (
        .clk(ap_clk),
        .rst_n(ap_rst_n),
        .rd_cmd_valid(rd_cmd_valid[2]),
        .rd_cmd_ready(rd_cmd_ready[2]),
        .rd_addr(rd_addr[2]),
        .rd_beats(rd_beats[2]),
        .rd_valid(rd_valid[2]),
        .rd_ready(rd_ready[2]),
        .rd_data(rd_data[2][31:0]),
        .rd_last(rd_last[2]),
        .rd_error(rd_error[2]),
        .rd_done_valid(rd_done_valid[2]),
        .rd_done_ready(rd_done_ready[2]),
        .rd_done_error(rd_done_error[2]),
        .wr_cmd_valid(wr_cmd_valid[2]),
        .wr_cmd_ready(wr_cmd_ready[2]),
        .wr_addr(wr_addr[2]),
        .wr_beats(wr_beats[2]),
        .wr_valid(wr_valid[2]),
        .wr_ready(wr_ready[2]),
        .wr_data(wr_data[2][31:0]),
        .wr_strb(wr_strb[2][3:0]),
        .wr_last(wr_last[2]),
        .wr_done_valid(wr_done_valid[2]),
        .wr_done_ready(wr_done_ready[2]),
        .wr_done_error(wr_done_error[2]),
        .araddr(m_axi_parameters_ARADDR),
        .arlen(m_axi_parameters_ARLEN),
        .arvalid(m_axi_parameters_ARVALID),
        .arready(m_axi_parameters_ARREADY),
        .rdata(m_axi_parameters_RDATA),
        .rlast(m_axi_parameters_RLAST),
        .rresp(m_axi_parameters_RRESP),
        .rvalid(m_axi_parameters_RVALID),
        .rready(m_axi_parameters_RREADY),
        .awaddr(),
        .awlen(),
        .awvalid(),
        .awready('0),
        .wdata(),
        .wstrb(),
        .wlast(),
        .wvalid(),
        .wready('0),
        .bresp('0),
        .bvalid('0),
        .bready()
    );
    assign rd_data[3][127:32] = '0;
    assign m_axi_workspace_ARSIZE = 3'd2;
    assign m_axi_workspace_ARBURST = 2'b01;
    assign m_axi_workspace_ARLOCK = 1'b0;
    assign m_axi_workspace_ARCACHE = 4'b0011;
    assign m_axi_workspace_ARPROT = 3'b000;
    assign m_axi_workspace_ARQOS = 4'b0000;
    assign m_axi_workspace_AWSIZE = 3'd2;
    assign m_axi_workspace_AWBURST = 2'b01;
    assign m_axi_workspace_AWLOCK = 1'b0;
    assign m_axi_workspace_AWCACHE = 4'b0011;
    assign m_axi_workspace_AWPROT = 3'b000;
    assign m_axi_workspace_AWQOS = 4'b0000;
    sanm_native_axi_port #(.DATA_BITS(32), .READ_ONLY(1'b0)) port_workspace (
        .clk(ap_clk),
        .rst_n(ap_rst_n),
        .rd_cmd_valid(rd_cmd_valid[3]),
        .rd_cmd_ready(rd_cmd_ready[3]),
        .rd_addr(rd_addr[3]),
        .rd_beats(rd_beats[3]),
        .rd_valid(rd_valid[3]),
        .rd_ready(rd_ready[3]),
        .rd_data(rd_data[3][31:0]),
        .rd_last(rd_last[3]),
        .rd_error(rd_error[3]),
        .rd_done_valid(rd_done_valid[3]),
        .rd_done_ready(rd_done_ready[3]),
        .rd_done_error(rd_done_error[3]),
        .wr_cmd_valid(wr_cmd_valid[3]),
        .wr_cmd_ready(wr_cmd_ready[3]),
        .wr_addr(wr_addr[3]),
        .wr_beats(wr_beats[3]),
        .wr_valid(wr_valid[3]),
        .wr_ready(wr_ready[3]),
        .wr_data(wr_data[3][31:0]),
        .wr_strb(wr_strb[3][3:0]),
        .wr_last(wr_last[3]),
        .wr_done_valid(wr_done_valid[3]),
        .wr_done_ready(wr_done_ready[3]),
        .wr_done_error(wr_done_error[3]),
        .araddr(m_axi_workspace_ARADDR),
        .arlen(m_axi_workspace_ARLEN),
        .arvalid(m_axi_workspace_ARVALID),
        .arready(m_axi_workspace_ARREADY),
        .rdata(m_axi_workspace_RDATA),
        .rlast(m_axi_workspace_RLAST),
        .rresp(m_axi_workspace_RRESP),
        .rvalid(m_axi_workspace_RVALID),
        .rready(m_axi_workspace_RREADY),
        .awaddr(m_axi_workspace_AWADDR),
        .awlen(m_axi_workspace_AWLEN),
        .awvalid(m_axi_workspace_AWVALID),
        .awready(m_axi_workspace_AWREADY),
        .wdata(m_axi_workspace_WDATA),
        .wstrb(m_axi_workspace_WSTRB),
        .wlast(m_axi_workspace_WLAST),
        .wvalid(m_axi_workspace_WVALID),
        .wready(m_axi_workspace_WREADY),
        .bresp(m_axi_workspace_BRESP),
        .bvalid(m_axi_workspace_BVALID),
        .bready(m_axi_workspace_BREADY)
    );
    assign m_axi_filter_work_ARSIZE = 3'd4;
    assign m_axi_filter_work_ARBURST = 2'b01;
    assign m_axi_filter_work_ARLOCK = 1'b0;
    assign m_axi_filter_work_ARCACHE = 4'b0011;
    assign m_axi_filter_work_ARPROT = 3'b000;
    assign m_axi_filter_work_ARQOS = 4'b0000;
    assign m_axi_filter_work_AWSIZE = 3'd4;
    assign m_axi_filter_work_AWBURST = 2'b01;
    assign m_axi_filter_work_AWLOCK = 1'b0;
    assign m_axi_filter_work_AWCACHE = 4'b0011;
    assign m_axi_filter_work_AWPROT = 3'b000;
    assign m_axi_filter_work_AWQOS = 4'b0000;
    sanm_native_axi_port #(.DATA_BITS(128), .READ_ONLY(1'b0)) port_filter_work (
        .clk(ap_clk),
        .rst_n(ap_rst_n),
        .rd_cmd_valid(rd_cmd_valid[4]),
        .rd_cmd_ready(rd_cmd_ready[4]),
        .rd_addr(rd_addr[4]),
        .rd_beats(rd_beats[4]),
        .rd_valid(rd_valid[4]),
        .rd_ready(rd_ready[4]),
        .rd_data(rd_data[4]),
        .rd_last(rd_last[4]),
        .rd_error(rd_error[4]),
        .rd_done_valid(rd_done_valid[4]),
        .rd_done_ready(rd_done_ready[4]),
        .rd_done_error(rd_done_error[4]),
        .wr_cmd_valid(wr_cmd_valid[4]),
        .wr_cmd_ready(wr_cmd_ready[4]),
        .wr_addr(wr_addr[4]),
        .wr_beats(wr_beats[4]),
        .wr_valid(wr_valid[4]),
        .wr_ready(wr_ready[4]),
        .wr_data(wr_data[4]),
        .wr_strb(wr_strb[4]),
        .wr_last(wr_last[4]),
        .wr_done_valid(wr_done_valid[4]),
        .wr_done_ready(wr_done_ready[4]),
        .wr_done_error(wr_done_error[4]),
        .araddr(m_axi_filter_work_ARADDR),
        .arlen(m_axi_filter_work_ARLEN),
        .arvalid(m_axi_filter_work_ARVALID),
        .arready(m_axi_filter_work_ARREADY),
        .rdata(m_axi_filter_work_RDATA),
        .rlast(m_axi_filter_work_RLAST),
        .rresp(m_axi_filter_work_RRESP),
        .rvalid(m_axi_filter_work_RVALID),
        .rready(m_axi_filter_work_RREADY),
        .awaddr(m_axi_filter_work_AWADDR),
        .awlen(m_axi_filter_work_AWLEN),
        .awvalid(m_axi_filter_work_AWVALID),
        .awready(m_axi_filter_work_AWREADY),
        .wdata(m_axi_filter_work_WDATA),
        .wstrb(m_axi_filter_work_WSTRB),
        .wlast(m_axi_filter_work_WLAST),
        .wvalid(m_axi_filter_work_WVALID),
        .wready(m_axi_filter_work_WREADY),
        .bresp(m_axi_filter_work_BRESP),
        .bvalid(m_axi_filter_work_BVALID),
        .bready(m_axi_filter_work_BREADY)
    );
    assign m_axi_packed_r_ARSIZE = 3'd4;
    assign m_axi_packed_r_ARBURST = 2'b01;
    assign m_axi_packed_r_ARLOCK = 1'b0;
    assign m_axi_packed_r_ARCACHE = 4'b0011;
    assign m_axi_packed_r_ARPROT = 3'b000;
    assign m_axi_packed_r_ARQOS = 4'b0000;
    assign m_axi_packed_r_AWSIZE = 3'd4;
    assign m_axi_packed_r_AWBURST = 2'b01;
    assign m_axi_packed_r_AWLOCK = 1'b0;
    assign m_axi_packed_r_AWCACHE = 4'b0011;
    assign m_axi_packed_r_AWPROT = 3'b000;
    assign m_axi_packed_r_AWQOS = 4'b0000;
    sanm_native_axi_port #(.DATA_BITS(128), .READ_ONLY(1'b0)) port_packed_r (
        .clk(ap_clk),
        .rst_n(ap_rst_n),
        .rd_cmd_valid(rd_cmd_valid[5]),
        .rd_cmd_ready(rd_cmd_ready[5]),
        .rd_addr(rd_addr[5]),
        .rd_beats(rd_beats[5]),
        .rd_valid(rd_valid[5]),
        .rd_ready(rd_ready[5]),
        .rd_data(rd_data[5]),
        .rd_last(rd_last[5]),
        .rd_error(rd_error[5]),
        .rd_done_valid(rd_done_valid[5]),
        .rd_done_ready(rd_done_ready[5]),
        .rd_done_error(rd_done_error[5]),
        .wr_cmd_valid(wr_cmd_valid[5]),
        .wr_cmd_ready(wr_cmd_ready[5]),
        .wr_addr(wr_addr[5]),
        .wr_beats(wr_beats[5]),
        .wr_valid(wr_valid[5]),
        .wr_ready(wr_ready[5]),
        .wr_data(wr_data[5]),
        .wr_strb(wr_strb[5]),
        .wr_last(wr_last[5]),
        .wr_done_valid(wr_done_valid[5]),
        .wr_done_ready(wr_done_ready[5]),
        .wr_done_error(wr_done_error[5]),
        .araddr(m_axi_packed_r_ARADDR),
        .arlen(m_axi_packed_r_ARLEN),
        .arvalid(m_axi_packed_r_ARVALID),
        .arready(m_axi_packed_r_ARREADY),
        .rdata(m_axi_packed_r_RDATA),
        .rlast(m_axi_packed_r_RLAST),
        .rresp(m_axi_packed_r_RRESP),
        .rvalid(m_axi_packed_r_RVALID),
        .rready(m_axi_packed_r_RREADY),
        .awaddr(m_axi_packed_r_AWADDR),
        .awlen(m_axi_packed_r_AWLEN),
        .awvalid(m_axi_packed_r_AWVALID),
        .awready(m_axi_packed_r_AWREADY),
        .wdata(m_axi_packed_r_WDATA),
        .wstrb(m_axi_packed_r_WSTRB),
        .wlast(m_axi_packed_r_WLAST),
        .wvalid(m_axi_packed_r_WVALID),
        .wready(m_axi_packed_r_WREADY),
        .bresp(m_axi_packed_r_BRESP),
        .bvalid(m_axi_packed_r_BVALID),
        .bready(m_axi_packed_r_BREADY)
    );
    assign m_axi_accumulator_ARSIZE = 3'd4;
    assign m_axi_accumulator_ARBURST = 2'b01;
    assign m_axi_accumulator_ARLOCK = 1'b0;
    assign m_axi_accumulator_ARCACHE = 4'b0011;
    assign m_axi_accumulator_ARPROT = 3'b000;
    assign m_axi_accumulator_ARQOS = 4'b0000;
    assign m_axi_accumulator_AWSIZE = 3'd4;
    assign m_axi_accumulator_AWBURST = 2'b01;
    assign m_axi_accumulator_AWLOCK = 1'b0;
    assign m_axi_accumulator_AWCACHE = 4'b0011;
    assign m_axi_accumulator_AWPROT = 3'b000;
    assign m_axi_accumulator_AWQOS = 4'b0000;
    sanm_native_axi_row_port port_accumulator (
        .clk(ap_clk),
        .rst_n(ap_rst_n),
        .rd_cmd_valid(rd_cmd_valid[6]),
        .rd_cmd_ready(rd_cmd_ready[6]),
        .rd_addr(rd_addr[6]),
        .rd_beats(rd_beats[6]),
        .rd_valid(rd_valid[6]),
        .rd_ready(rd_ready[6]),
        .rd_data(rd_data[6]),
        .rd_last(rd_last[6]),
        .rd_error(rd_error[6]),
        .rd_done_valid(rd_done_valid[6]),
        .rd_done_ready(rd_done_ready[6]),
        .rd_done_error(rd_done_error[6]),
        .wr_cmd_valid(wr_cmd_valid[6]),
        .wr_cmd_ready(wr_cmd_ready[6]),
        .wr_addr(wr_addr[6]),
        .wr_beats(wr_beats[6]),
        .wr_row_mode,
        .wr_row_abort,
        .wr_valid(wr_valid[6]),
        .wr_ready(wr_ready[6]),
        .wr_data(wr_data[6]),
        .wr_strb(wr_strb[6]),
        .wr_last(wr_last[6]),
        .wr_done_valid(wr_done_valid[6]),
        .wr_done_ready(wr_done_ready[6]),
        .wr_done_error(wr_done_error[6]),
        .araddr(m_axi_accumulator_ARADDR),
        .arlen(m_axi_accumulator_ARLEN),
        .arvalid(m_axi_accumulator_ARVALID),
        .arready(m_axi_accumulator_ARREADY),
        .rdata(m_axi_accumulator_RDATA),
        .rlast(m_axi_accumulator_RLAST),
        .rresp(m_axi_accumulator_RRESP),
        .rvalid(m_axi_accumulator_RVALID),
        .rready(m_axi_accumulator_RREADY),
        .awaddr(m_axi_accumulator_AWADDR),
        .awlen(m_axi_accumulator_AWLEN),
        .awvalid(m_axi_accumulator_AWVALID),
        .awready(m_axi_accumulator_AWREADY),
        .wdata(m_axi_accumulator_WDATA),
        .wstrb(m_axi_accumulator_WSTRB),
        .wlast(m_axi_accumulator_WLAST),
        .wvalid(m_axi_accumulator_WVALID),
        .wready(m_axi_accumulator_WREADY),
        .bresp(m_axi_accumulator_BRESP),
        .bvalid(m_axi_accumulator_BVALID),
        .bready(m_axi_accumulator_BREADY)
    );

    assign read_response[0] = m_axi_activations_RVALID && m_axi_activations_RREADY ? m_axi_activations_RRESP : '0;
    assign write_response[0] = m_axi_activations_BVALID && m_axi_activations_BREADY ? m_axi_activations_BRESP : '0;
    assign read_response[1] = m_axi_weights_RVALID && m_axi_weights_RREADY ? m_axi_weights_RRESP : '0;
    assign write_response[1] = '0;
    assign read_response[2] = m_axi_parameters_RVALID && m_axi_parameters_RREADY ? m_axi_parameters_RRESP : '0;
    assign write_response[2] = '0;
    assign read_response[3] = m_axi_workspace_RVALID && m_axi_workspace_RREADY ? m_axi_workspace_RRESP : '0;
    assign write_response[3] = m_axi_workspace_BVALID && m_axi_workspace_BREADY ? m_axi_workspace_BRESP : '0;
    assign read_response[4] = m_axi_filter_work_RVALID && m_axi_filter_work_RREADY ? m_axi_filter_work_RRESP : '0;
    assign write_response[4] = m_axi_filter_work_BVALID && m_axi_filter_work_BREADY ? m_axi_filter_work_BRESP : '0;
    assign read_response[5] = m_axi_packed_r_RVALID && m_axi_packed_r_RREADY ? m_axi_packed_r_RRESP : '0;
    assign write_response[5] = m_axi_packed_r_BVALID && m_axi_packed_r_BREADY ? m_axi_packed_r_BRESP : '0;
    assign read_response[6] = m_axi_accumulator_RVALID && m_axi_accumulator_RREADY ? m_axi_accumulator_RRESP : '0;
    assign write_response[6] = m_axi_accumulator_BVALID && m_axi_accumulator_BREADY ? m_axi_accumulator_BRESP : '0;
    assign finish_status = engine_status == 32'd2 && first_fault_record != 0 ? first_fault_record : engine_status;
    sanm_first_fault first_fault (
        .clk(ap_clk), .rst_n(ap_rst_n), .start(start_valid && start_ready), .finish(finish_valid),
        .phase(fault_phase), .read_response, .write_response, .actor_error(fault_actors),
        .read_data_error(rd_valid & rd_error), .read_end_error(rd_done_valid & rd_done_error),
        .write_end_error(wr_done_valid & wr_done_error), .record(first_fault_record)
    );
endmodule
