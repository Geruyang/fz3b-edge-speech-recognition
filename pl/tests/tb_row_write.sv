`timescale 1ns/1ps

// Identical AXI memory model for the unmodified linear port and the row-capable
// socket. The independently computed addresses and partial strobes are checked
// on each accepted bus beat. The model never uses any private DUT signals.
module tb_row_write;
    logic clk=0, rst_n=0;
    always #2.5 clk=!clk;
    logic batched=1, launch=0, abort=0, stalls=0, hold_aw=0, hold_done=0, illegal=0;
    logic clear_score=0, mux_check=0;
    logic [1:0] socket_mode=0;
    logic hold_w_after_first=0;
    logic [1:0] mode=1;
    logic [31:0] base=0;
    int words=0, latency=37, error_index=-1, wrong_last=-1;
    int ticks, cmds, source_words, receipts, addresses, addressed_words, payloads, written_words;
    int write_segment, write_offset, bs, peak, first_tick, last_tick, cutoff, cutoff_inputs;
    int aw_stalls, w_stalls, zero_strobes, done_stalls;
    int lengths[1024], due[1024];
    logic [31:0] physical_address[1024];
    logic [1:0] cr,sr,dv,de,av,wv,wl,br;
    logic [1:0][31:0] aa;
    logic [1:0][7:0] al;
    logic [1:0][127:0] wd;
    logic [1:0][15:0] ws;
    logic awready,wready,bvalid;
    logic [1:0] bresp;
    wire awvalid=av[batched], wvalid=wv[batched], done_valid=dv[batched];
    wire [31:0] awaddr=aa[batched];
    wire [7:0] awlen=al[batched];
    wire [127:0] wdata=wd[batched];
    wire [15:0] wstrb=ws[batched];
    wire wlast=wl[batched], bready=br[batched], done_error=de[batched];
    wire done_ready=!hold_done;
    wire cmd_valid = launch && cmds < (batched ? 1 : words/4);
    int last_source, source_pause;
    always @(negedge clk) begin
        if (!rst_n || clear_score) begin last_source=0; source_pause=18; end
        else if (source_words!=last_source) begin
            last_source=source_words;
            source_pause=(source_words%4)==0 ? 5+(source_words/4)%7 : 0;
        end else if (source_pause>0) source_pause--;
    end
    wire s_valid = launch && !illegal && source_words < words &&
                   (mode!=3 || source_pause==0 || cutoff>=0);
    wire s_last = (batched ? (source_words == words-1) : ((source_words%4)==3)) ^ (source_words == wrong_last);
    wire [31:0] stride= mode==2 ? 8192 : 6144;
    wire [31:0] cmd_addr=batched ? base : base+cmds*stride;
    wire [15:0] beats=batched ? 16'(words) : 16'd4;
    function automatic logic [127:0] sample(input int i);
        return {32'h163746c2^i,32'h8129a138+i,32'h4b5aa404-i,32'hfe470935^i};
    endfunction
    function automatic logic [15:0] strobe(input int i);
        return 16'hffff ^ (16'd1 << (i % 16));
    endfunction
    wire [127:0] s_data=sample(source_words);
    wire [15:0] s_strb=strobe(source_words);

    for(genvar g=0;g<2;g++) begin : port
        if(g==0) begin : baseline
            sanm_native_axi_port #(.DATA_BITS(128)) dut (
                .clk,.rst_n,.rd_cmd_valid(1'b0),.rd_addr(32'b0),.rd_beats(16'b0),.rd_ready(1'b0),.rd_done_ready(1'b0),
                .arready(1'b0),.rvalid(1'b0),.rdata(128'b0),.rlast(1'b0),.rresp(2'b0),
                .wr_cmd_valid(cmd_valid&&!batched),.wr_cmd_ready(cr[g]),.wr_addr(cmd_addr),.wr_beats(beats),
                .wr_valid(s_valid&&!batched),.wr_ready(sr[g]),.wr_data(s_data),.wr_strb(s_strb),.wr_last(s_last),
                .wr_done_valid(dv[g]),.wr_done_ready(done_ready),.wr_done_error(de[g]),
                .awvalid(av[g]),.awready,.awaddr(aa[g]),.awlen(al[g]),.wvalid(wv[g]),.wready,
                .wdata(wd[g]),.wstrb(ws[g]),.wlast(wl[g]),.bvalid,.bready(br[g]),.bresp);
        end else begin : row_socket
            sanm_native_axi_row_port dut (
                .clk,.rst_n,.rd_cmd_valid(1'b0),.rd_addr(32'b0),.rd_beats(16'b0),.rd_ready(1'b0),.rd_done_ready(1'b0),
                .arready(1'b0),.rvalid(1'b0),.rdata(128'b0),.rlast(1'b0),.rresp(2'b0),
                .wr_row_mode(mux_check ? socket_mode : mode),.wr_row_abort(abort),
                .wr_cmd_valid(cmd_valid&&batched),.wr_cmd_ready(cr[g]),.wr_addr(cmd_addr),.wr_beats(beats),
                .wr_valid(s_valid&&batched),.wr_ready(sr[g]),.wr_data(s_data),.wr_strb(s_strb),.wr_last(s_last),
                .wr_done_valid(dv[g]),.wr_done_ready(done_ready),.wr_done_error(de[g]),
                .awvalid(av[g]),.awready,.awaddr(aa[g]),.awlen(al[g]),.wvalid(wv[g]),.wready,
                .wdata(wd[g]),.wstrb(ws[g]),.wlast(wl[g]),.bvalid,.bready(br[g]),.bresp);
        end
    end
    // Backpressure schedules are independent. The target may wait for AW before W.
    assign awready=rst_n && !(hold_aw && addresses>=1) && (!stalls || ((ticks%17)>=5));
    assign wready=rst_n && write_segment<addresses && !(hold_w_after_first && write_segment>=1 && cutoff<0)
                  && (!stalls || ((ticks%13)>=4));
    assign bvalid=rst_n && bs<payloads && ticks>=due[bs];
    assign bresp=bs==error_index ? 2'b10 : 2'b00;

    logic stalled_aw, stalled_w, stalled_done;
    logic [39:0] held_aw;
    logic [144:0] held_w;
    logic held_error;
    always @(posedge clk) begin : scoreboard
        int col, remaining, page, burst, pending;
        logic [31:0] expected_address;
        if(!rst_n || clear_score) begin
            ticks<=0; cmds<=0; source_words<=0; receipts<=0; addresses<=0; addressed_words<=0;
            payloads<=0; written_words<=0; write_segment<=0; write_offset<=0; bs<=0;
            peak<=0; first_tick<=-1; last_tick<=-1; cutoff<=-1; cutoff_inputs<=-1;
            aw_stalls<=0; w_stalls<=0; zero_strobes<=0; done_stalls<=0;
            stalled_aw<=0; stalled_w<=0; stalled_done<=0;
        end else begin
            ticks<=ticks+1;
            if(ticks>40000) $fatal(1,"timeout mode=%d receipts=%d cmd/aw/w/b=%d/%d/%d/%d source=%d",mode,receipts,cmds,addresses,written_words,bs,source_words);
            if(stalled_aw && (!awvalid || held_aw!=={awaddr,awlen})) $fatal(1,"AW changed before acceptance");
            if(stalled_w && (!wvalid || held_w!=={wdata,wstrb,wlast})) $fatal(1,"W changed before acceptance");
            if(stalled_done && (!done_valid || held_error!==done_error)) $fatal(1,"logical receipt changed");
            stalled_aw<=awvalid&&!awready; held_aw<={awaddr,awlen};
            stalled_w<=wvalid&&!wready; held_w<={wdata,wstrb,wlast};
            stalled_done<=done_valid&&!done_ready; held_error<=done_error;
            if(awvalid&&!awready) aw_stalls<=aw_stalls+1;
            if(wvalid&&!wready) w_stalls<=w_stalls+1;
            if(done_valid&&!done_ready) done_stalls<=done_stalls+1;
            if(cmd_valid&&cr[batched]) begin
                if(cmds==0) first_tick<=ticks;
                cmds<=cmds+1;
            end
            if(s_valid&&sr[batched]) source_words<=source_words+1;
            // A VALID already raised at the fault edge remains a legal obligation.
            if(cutoff<0 && (abort || (bvalid&&bready&&bresp!=0) ||
                              (s_valid&&sr[batched]&&source_words==wrong_last))) begin
                cutoff<=addresses+int'(awvalid);
                cutoff_inputs<=source_words+int'(s_valid&&sr[batched]);
            end
            if(cutoff>=0 && awvalid && addresses>=cutoff) $fatal(1,"new AW after a latched fault");
            if(illegal && (awvalid||wvalid)) $fatal(1,"invalid command reached AXI");
            if(mode==3 && awvalid && !stalled_aw && addressed_words%4==0 && cutoff<0 &&
               (!s_valid || source_words!=addressed_words))
                $fatal(1,"new V row AW lacks a fully buffered row source");
            if(awvalid&&awready) begin
                expected_address=mode==0 ? base+addressed_words*16 : base+(addressed_words/4)*stride+(addressed_words%4)*16;
                col=addressed_words%4; remaining=mode==0 ? words-addressed_words : 4-col;
                if(remaining>64) remaining=64;
                page=(4096-int'(expected_address[11:0]))/16;
                burst=remaining<page?remaining:page;
                if(awaddr!==expected_address || (int'(awlen)+1)!=burst || addressed_words>=words)
                    $fatal(1,"burst %0d addr=%h len=%d expected addr=%h beats=%d",addresses,awaddr,awlen,expected_address,burst);
                physical_address[addresses]<=awaddr; lengths[addresses]<=burst;
                addressed_words<=addressed_words+burst; addresses<=addresses+1;
            end
            if(wvalid&&wready) begin
                if(write_segment>=addresses) $fatal(1,"accepted W without an AW");
                expected_address=mode==0 ? base+written_words*16 : base+(written_words/4)*stride+(written_words%4)*16;
                if(physical_address[write_segment]+16*write_offset!==expected_address ||
                   wlast!==(write_offset==lengths[write_segment]-1)) $fatal(1,"write address or WLAST at beat %d",written_words);
                if(wstrb===0 && (cutoff>=0 || abort || (bvalid&&bready&&bresp!=0) || wrong_last>=0))
                    zero_strobes<=zero_strobes+1;
                else if(wdata!==sample(written_words) || wstrb!==strobe(written_words) ||
                        (cutoff_inputs>=0 && written_words>=cutoff_inputs))
                    $fatal(1,"lane/data/unsafe strobe mismatch at beat %d",written_words);
                written_words<=written_words+1;
                if(wlast) begin
                    write_offset<=0; write_segment<=write_segment+1;
                    due[payloads]<=ticks+latency; payloads<=payloads+1;
                end else write_offset<=write_offset+1;
            end
            if(bvalid && bready) begin
                bs<=bs+1;
                if(mux_check && ((port[1].row_socket.dut.linear_port.bready &&
                   port[1].row_socket.dut.linear_port.bvalid) !== (mode==0) ||
                   (port[1].row_socket.dut.row_writer.bready &&
                    port[1].row_socket.dut.row_writer.bvalid) !== (mode!=0)))
                    $fatal(1,"one B must handshake only on the command owner");
            end
            pending=addresses+int'(awvalid&&awready)-bs-int'(bvalid&&bready);
            if(pending>peak) peak<=pending;
            if(pending>4 || pending<0) $fatal(1,"credit overflow or underflow");
            if(done_valid) begin
                if(addresses!=bs || addressed_words!=written_words || awvalid || wvalid)
                    $fatal(1,"receipt before AW/W/B drained");
                if(done_ready) begin
                    receipts<=receipts+1; last_tick<=ticks;
                end
            end
        end
    end

    task automatic setup(input bit row_path, input int m, input int count, input logic [31:0] start,
                         input bit noisy=0, input bit invalid=0);
        @(negedge clk);
        rst_n=0; launch=0; abort=0; hold_aw=0; hold_done=0; hold_w_after_first=0; wrong_last=-1; error_index=-1;
        mux_check=0; clear_score=0;
        batched=row_path; mode=2'(m); words=count; base=start; stalls=noisy; illegal=invalid;
        repeat(3) @(negedge clk); rst_n=1; launch=1;
    endtask
    task automatic socket_job(input int requested_mode, input int count, input logic [31:0] addr,
                              input bit initialize);
        // On subsequent jobs reset only the bench's accounting. The accelerator,
        // its address issuers and all write-response pointers remain live.
        @(negedge clk);
        launch=0; clear_score=1; rst_n=!initialize; batched=1; mode=2'(requested_mode);
        socket_mode=mode; mux_check=1; words=count; base=addr; abort=0; stalls=1; hold_aw=0;
        hold_done=1; hold_w_after_first=0; illegal=0; error_index=-1; wrong_last=-1;
        repeat(3) @(negedge clk); clear_score=0; rst_n=1; launch=1;
        do @(negedge clk); while(cmds==0);
        // Deliberately change the mode *after* command acceptance and before
        // any of its delayed responses arrive. Physical owner must stay locked.
        socket_mode = mode==0 ? 2'd2 : 2'd0;
        wait(done_valid); repeat(5) @(negedge clk);
        if(done_error || source_words!=count || written_words!=count || zero_strobes!=0 || bs!=addresses)
            $fatal(1,"owner handoff lost or crossed a transfer");
        hold_done=0; wait(receipts==1); @(negedge clk); launch=0;
        if(awvalid || wvalid || bready || done_valid) $fatal(1,"socket not clean at next command");
        $display("ROW_SAME_RESET owner=%0d changed_pin=%0d words=%0d AW=%0d B=%0d",mode,socket_mode,count,addresses,bs);
    endtask
    task automatic good(input bit row_path, input int m, input int n, input logic [31:0] addr,
                        input bit noisy, output int duration);
        setup(row_path,m,4*n,addr,noisy);
        wait(receipts==(batched?1:n)); @(negedge clk);
        if(source_words!=words || written_words!=words || zero_strobes || done_error)
            $fatal(1,"good transfer incomplete");
        if(batched && m!=3 && n>=4 && peak!=4) $fatal(1,"four credits never exercised");
        if(noisy && (!aw_stalls || !w_stalls)) $fatal(1,"both AXI stall paths required");
        duration=last_tick-first_tick+1;
        $display("ROW_OK batch=%0d mode=%0d rows=%0d base=%h delayB=%0d cycles=%0d aw=%0d beats=%0d B=%0d peak=%0d aw_stalls=%0d w_stalls=%0d",batched,m,n,addr,latency,duration,addresses,written_words,bs,peak,aw_stalls,w_stalls);
    endtask
    task automatic invalid_case(input int m,input int n,input logic [31:0] addr);
        setup(1,m,n,addr,0,1);
        wait(done_valid); @(negedge clk);
        if(!done_error || addresses || written_words || bs) $fatal(1,"invalid command published");
        $display("ROW_REJECT mode=%0d count=%0d base=%h",m,n,addr);
    endtask
    task automatic fault_end(input string case_id);
        wait(done_valid); repeat(8) @(negedge clk);
        if(!done_error || source_words!=words || addressed_words!=written_words || addresses!=bs ||
           cutoff<0 || cutoff>=words/4 || !zero_strobes || done_stalls<6)
            $fatal(1,"fault failed to suppress and drain case=%s aw=%d cutoff=%d source=%d zero=%d",case_id,addresses,cutoff,source_words,zero_strobes);
        hold_done=0; wait(receipts==1); @(negedge clk);
        $display("ROW_FAULT_OK case=%s cmd_beats=%0d consumed=%0d aw=%0d B=%0d physical_beats=%0d zero_strobe=%0d",case_id,words,source_words,addresses,bs,written_words,zero_strobes);
    endtask
    initial begin
        int ordinary, batch, unused;
        good(0,1,171,32'h140000,0,ordinary); good(1,1,171,32'h140000,0,batch);
        if(batch>=ordinary) $fatal(1,"no speed benefit under slow responses");
        $display("ROW_PAIRED_TIMING reference=%0d batch=%0d rows=171 delayB=37",ordinary,batch);
        good(0,2,171,32'h140000,0,ordinary); good(1,2,171,32'h140000,0,batch);
        good(0,1,8,32'h4ff0,1,unused); good(1,1,8,32'h4ff0,1,unused);
        good(1,2,192,32'h8ff0,1,unused); good(1,1,1,32'h3fffffc0,0,unused);
        good(1,3,171,32'h140000,1,unused);
        good(1,3,8,32'h4ff0,1,unused);
        invalid_case(3,0,32'h4000); invalid_case(1,0,32'h4000); invalid_case(1,5,32'h4000);
        invalid_case(2,772,32'h4000); invalid_case(2,4,32'h4001); invalid_case(1,8,32'h3fffffc0);
        setup(1,1,128,32'h24ff0,1); hold_done=1; hold_aw=1;
        do @(negedge clk); while(!(addresses==1 && awvalid && !awready));
        abort=1; @(negedge clk); abort=0;
        repeat(5) @(negedge clk); hold_aw=0;
        fault_end("pulsed_abort_held_AW");
        if(addresses!=2) $fatal(1,"pre-fault pending AW was not retired");
        setup(1,3,128,32'h24ff0,1); hold_done=1; hold_aw=1;
        do @(negedge clk); while(!(addresses==1 && awvalid && !awready));
        abort=1; @(negedge clk); abort=0;
        repeat(5) @(negedge clk); hold_aw=0;
        fault_end("guarded_V_abort_split_AW");
        if(addresses!=2) $fatal(1,"guarded V failed to retire accepted/held segments");
        setup(1,2,128,32'h30000,1); hold_done=1; error_index=0; hold_w_after_first=1;
        fault_end("BRESP_error");
        setup(1,1,128,32'h40ff0,1); hold_done=1; wrong_last=1;
        fault_end("actor_early_last");
        socket_job(0,17,32'h080ff0,1);
        socket_job(1,36,32'h091ff0,0);
        socket_job(0,71,32'h0a0000,0);
        socket_job(2,28,32'h0b0fe0,0);
        socket_job(3,28,32'h0b0fe0,0);
        socket_job(0,5,32'h0c0020,0);
        $display("SANM_NATIVE_ROW_WRITE_PASS");
        $finish;
    end
endmodule
