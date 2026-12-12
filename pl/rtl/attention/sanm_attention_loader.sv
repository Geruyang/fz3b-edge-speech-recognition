// One committed Q/K/V plane. Incoming DWORDs are consumed low lane first.
module sanm_attention_loader (
    input logic clk, rst_n, halt,
    input logic start, input logic [1:0] operand, input logic [3:0] plane,
    input logic [7:0] rows, input logic [31:0] extent, q_scale, base,
    output logic busy, done, error, progress, output logic [31:0] plane_scale,
    output logic rd_cmd_valid, input logic rd_cmd_ready, output logic [31:0] rd_addr,
    input logic rd_valid, output logic rd_ready, input logic [127:0] rd_data,
    input logic rd_last, rd_error, rd_done_valid, rd_done_error,
    output logic rd_done_ready,
    output logic mem_we, output logic [9:0] mem_addr, output logic [255:0] mem_word
);
    typedef enum logic [3:0] {IDLE,SCALE,INV,DOT_SCALE,ROOT_SCALE,VALUE_SCALE,
                              READ_CMD,READ_DATA,READ_DRAIN,FINISH} state_t;
    state_t state;
    logic scalar_pending, beat_hold, read_done, input_finished, cmd_stalled;
    logic [31:0] scale, inverse, combined;
    logic [31:0] load_extent, q_saved, load_base;
    logic [7:0] row, nrows;
    logic [3:0] load_plane;
    logic [1:0] load_op, lane;
    logic [127:0] beat;
    logic [5:0] beat_count;
    logic [7:0] returned;
    logic [255:0] partial;
    logic fp_i, fp_ready, fp_v;
    logic [3:0] op;
    logic [31:0] a,b,result;
    wire scalar_state = state inside {SCALE,INV,DOT_SCALE,ROOT_SCALE,VALUE_SCALE};
    wire request_fire=fp_i && fp_ready;
    wire consume_beat=rd_valid && rd_ready;
    wire finish_read=rd_done_valid && rd_done_ready;
    function automatic logic [7:0] signed_code(input logic [31:0] x);
        logic [24:0] sig,remnant;
        logic [7:0] whole;
        logic [4:0] shift;
        logic tie_up;
        begin
            sig={2'b01,x[22:0]};
            shift=5'(150-x[30:23]);
            whole=8'(sig>>shift);
            remnant=sig&((25'd1<<shift)-25'd1);
            tie_up=(remnant>(25'd1<<(shift-1))) ||
                   ((remnant==(25'd1<<(shift-1))) && whole[0]);
            if(x[30:23]<126) whole=0;
            else if(x[30:23]>=134 || whole>=127) whole=127;
            else whole=whole+8'(tie_up);
            signed_code=x[31] ? -whole : whole;
        end
    endfunction
    wire [7:0] code_byte=signed_code(result);
    logic bad_word;
    always_comb begin
        bad_word=0;
        for(int j=0;j<4;j++)
            if(rd_data[j*32+:31]>load_extent[30:0] || rd_data[j*32+23+:8]==8'hff) bad_word=1;
        op=4'd2; a='0;b='0;
        case(state)
            SCALE: begin op=3; a=load_extent;b=32'h42fe0000; end
            INV: begin op=3;a=32'h3f800000;b=scale;end
            DOT_SCALE: begin a=q_saved;b=scale;end
            ROOT_SCALE: begin a=combined;b=32'h3db504f3;end
            VALUE_SCALE: begin a=scale;b=32'h38000000;end
            READ_DATA: begin a=beat[32*lane+:32];b=inverse;end
            default: ;
        endcase
        fp_i=!halt && ((scalar_state && !scalar_pending) || (state==READ_DATA && beat_hold));
    end
    sanm_fp_lane #(.OP_MASK(10'h00c)) fp (.clk,.rst_n,.s_valid(fp_i),.s_ready(fp_ready),
        .s_op(op),.s_a(a),.s_b(b),.m_valid(fp_v),.m_ready(1'b1),.m_data(result));
    assign busy=state!=IDLE;
    assign done=state==FINISH;
    assign rd_cmd_valid=state==READ_CMD && (!halt || cmd_stalled);
    // One 512-byte row. The command can cross a physical 4 KiB boundary;
    // the transport is responsible for the required AXI burst split.
    assign rd_addr=load_base+({24'd0,row}<<12)+({24'd0,row}<<11)+({28'd0,load_plane}<<9);
    assign rd_ready=state==READ_DRAIN || (state==READ_DATA && !input_finished &&
                    (!beat_hold || (lane==3 && request_fire)));
    assign rd_done_ready=state==READ_DRAIN || state==READ_DATA;
    assign mem_addr={row,returned[6:5]};
    assign mem_word={code_byte,partial[255:8]};
    assign mem_we=state==READ_DATA && fp_v && returned[4:0]==31 && !halt && !error;
    assign progress=request_fire || mem_we;
    always_ff @(posedge clk) begin
        if(!rst_n) begin state<=IDLE;error<=0;scalar_pending<=0;cmd_stalled<=0;end
        else begin
            cmd_stalled<=rd_cmd_valid && !rd_cmd_ready;
            if(state==IDLE && start) begin
                load_extent<=extent;load_plane<=plane;nrows<=rows;load_op<=operand;
                load_base<=base;q_saved<=q_scale;row<=0;error<=0;scalar_pending<=0;
                if(extent[30:0]==0) begin scale<=32'h3f800000;state<=INV;end
                else state<=SCALE;
            end
            if(scalar_state) begin
                if(request_fire) scalar_pending<=1;
                if(fp_v) begin
                    scalar_pending<=0;
                    case(state)
                        SCALE: begin scale<=result;state<=INV;end
                        INV: begin
                            inverse<=result;
                            case(load_op)
                                0:begin plane_scale<=scale;state<=READ_CMD;end
                                1:state<=DOT_SCALE;
                                default:state<=VALUE_SCALE;
                            endcase
                        end
                        DOT_SCALE:begin combined<=result;state<=ROOT_SCALE;end
                        default:begin plane_scale<=result;state<=READ_CMD;end
                    endcase
                end
            end
            if(state==READ_CMD && rd_cmd_valid && rd_cmd_ready) begin
                state<=READ_DATA;beat_hold<=0;lane<=0;beat_count<=0;returned<=0;
                read_done<=0;input_finished<=0;
            end
            if(state==READ_DATA) begin
                if(request_fire) begin lane<=lane+1'b1;if(lane==3)beat_hold<=0;end
                if(consume_beat) begin
                    beat<=rd_data;beat_hold<=1;lane<=0;beat_count<=beat_count+1'b1;
                    if(rd_last)input_finished<=1;
                    if(rd_error || bad_word || rd_last!=(beat_count==31)) begin
                        error<=1;state<=finish_read ? FINISH : READ_DRAIN;
                    end
                end
                if(fp_v) begin partial<={code_byte,partial[255:8]};returned<=returned+1'b1;end
                if(finish_read)begin
                    read_done<=1;
                    if(rd_done_error || (!input_finished && !(consume_beat && rd_last))) begin error<=1;state<=FINISH;end
                end
                if((read_done || (finish_read && !rd_done_error)) &&
                   (returned==128 || (fp_v && returned==127)) && !error && !halt) begin
                    if(row+1'b1==nrows)state<=FINISH;
                    else begin row<=row+1'b1;state<=READ_CMD;end
                end
            end
            if(state==READ_DRAIN && finish_read)state<=FINISH;
            if(halt && !(state inside {IDLE,READ_DRAIN,FINISH})) begin
                error<=1;
                if(state==READ_CMD && cmd_stalled)
                    state<=rd_cmd_ready ? READ_DRAIN : READ_CMD;
                else if(state==READ_DATA && !read_done && !finish_read)state<=READ_DRAIN;
                else state<=FINISH;
            end
            if(state==FINISH)state<=IDLE;
        end
    end
endmodule
