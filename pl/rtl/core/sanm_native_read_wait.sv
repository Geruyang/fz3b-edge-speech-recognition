// Data starvation after a logical command. Stop counting at its last data
// beat, even when the separate logical receipt is delayed.
module sanm_native_read_wait (
    input logic clk, rst_n, job_start,
    input logic [6:0] command_fire, data_valid, data_ready, data_last, rejected,
    output logic observed_rd_wait
);
    logic [6:0] outstanding;
    wire [6:0] data_end = data_valid & data_ready & data_last;
    always_ff @(posedge clk) begin
        if (!rst_n || job_start) outstanding <= '0;
        else outstanding <= (outstanding & ~(data_end | rejected)) | command_fire;
    end
    assign observed_rd_wait = |(outstanding & data_ready & ~data_valid);
endmodule
