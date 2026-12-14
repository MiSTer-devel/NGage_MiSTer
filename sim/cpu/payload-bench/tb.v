`timescale 1ns/1ps
// Synthetic memory responder used in the original ngage2 payload comparison.
module bench;
    reg clk=0, reset=1;
    always #5 clk=~clk;
    wire cyc,we,code,ack;
    wire [31:0] address,wdata,rdata;
    wire [3:0] be;
    reg [31:0] rom[0:65535], ram[0:65535];
    reg [31:0] payload[0:262143], firmware[0:262143];
    reg [4095:0] payload_file, firmware_file;
    integer payload_ops=0,helper_ops=0,start_payload_ops=0,start_helper_ops=0;
    integer lane,n;
    integer i_wait=0,d_wait=0,waited=0;
    integer cycles=0,max_cycles=3000000;
    integer scalar_reads=0,scalar_writes=0,line_requests=0,line_beats=0;
    integer retired_proxy=0,start_cycle=-1,start_retired=0;
    integer start_reads=0,start_writes=0,start_lines=0,start_beats=0,windows=0;
    reg [31:0] begin_pc=0,end_pc=0;
    reg [4095:0] program_file;
    reg [31:0] payload_base=32'h10000000;
    reg [31:0] helper_base=32'h50300000;

    wire dv,dcfail,last,pabt,und,swi,irq,fiq;
    wire [1:0] dabt;
    wire [31:0] dpc,cpsr;
    wire burst;
    arm925t dut (
        .clk(clk),.reset(reset),.irq(1'b0),.fiq(1'b0),
        .bus_req(cyc),.bus_we(we),.bus_addr(address),.bus_be(be),
        .bus_wdata(wdata),.bus_burst(burst),.bus_bte(),
        .bus_rdata(rdata),.bus_ack(ack),.bus_err(1'b0),
        .bus_no_late_error(1'b1),
        .dbg_wb_valid(dv),.dbg_wb_dvalid(dcfail),.dbg_wb_uop_last(last),
        .dbg_wb_dabt(dabt),.dbg_wb_pabt(pabt),.dbg_wb_und(und),
        .dbg_wb_swi(swi),.dbg_wb_irq(irq),.dbg_wb_fiq(fiq),
        .dbg_wb_pc(dpc),.dbg_wb_cpsr(cpsr)
    );
    function in_region(input [31:0] addr, base);
        in_region = addr >= base && addr - base < 32'h100000;
    endfunction

    assign code = address < 32'h40000 ||
        in_region(address, payload_base) || in_region(address, 32'h50300000);

    // Read fills: four 32-bit wrap beats over a 16-bit/cycle backend.
    // Every write beat uses the original scalar32 per-word wait contract,
    // including burst writebacks; burst framing never discounts a write.
    // First word: initial profile wait + registered delivery of two halfwords.
    // Remaining words: two clocks each; no repeated transaction startup.
    reg in_burst=0;
    wire is_line=!we && (burst||in_burst);
    function [31:0] load_word(input [31:0] addr);
        if(addr<32'h40000) load_word=rom[addr[17:2]];
        else if(in_region(addr, payload_base)) load_word=payload[addr[19:2]];
        else if(addr>=32'h50300000 && addr<32'h50400000) load_word=firmware[addr[19:2]];
        else if(addr>=32'h0a000000 && addr<32'h0a040000)
            load_word=ram[addr[17:2]];
        else load_word=0;
    endfunction

    // W completion, including condition-failed instructions. Last excludes
    // internal block-transfer beats and aborted-base restore. Exception
    // records cannot fire a marker. PC is canonical for ARM and Thumb.
    wire [31:0] retire_pc=dpc-(cpsr[5]?32'd4:32'd8);
    wire retire=(dv||dcfail)&&last&&!(|dabt)&&!pabt&&!und&&!swi&&!irq&&!fiq;
    assign ack=cyc&&waited>= (is_line ?
        (in_burst?1:(code?i_wait:d_wait)+3) : (code?i_wait:d_wait));
    assign rdata=load_word(address);

    reg waiting=0;
    reg [69:0] held_packet;
    always @(posedge clk) begin
        if(reset) begin
            waited<=0;waiting<=0;
        end else begin
            cycles=cycles+1;
            if(cycles>max_cycles)$fatal(1,"benchmark timeout pc=%h",retire_pc);
            if(waiting && (!cyc || {we,code,address,wdata,be}!==held_packet))
                $fatal(1,"scalar request changed while waiting");
            waiting<=cyc&&!ack;
            held_packet<={we,code,address,wdata,be};
            if(!cyc || ack) waited<=0;
            else waited<=waited+1;

            if(retire) begin
                retired_proxy=retired_proxy+1;
                if(in_region(retire_pc, payload_base))payload_ops=payload_ops+1;
                if(in_region(retire_pc, helper_base))helper_ops=helper_ops+1;
            end
            if(trace_on && windows==2 && start_cycle>=0 &&
               retire && in_region(retire_pc, payload_base))
                $display("TRACE_RET pc=%h",retire_pc);
            if(ack)begin
                if(code)begin if(we)cw=cw+1;else cr=cr+1;end
                else begin if(we)dw=dw+1;else dr=dr+1;end
            end
            if(drain_start>=0 && !dut.u_top.dc_writeback_busy) begin
                $display("DRAIN index=%0d extra_cycles=%0d extra_scalar_writes=%0d",drain_index,cycles-drain_start,scalar_writes-drain_writes);
                drain_start=-1;
            end
            if(retire && retire_pc==begin_pc) begin
                scr=cr;sdr=dr;scw=cw;sdw=dw;
                if(!dut.u_top.cpu_mmu_en || !dut.u_top.cpu_dc_en || !dut.u_top.cpu_ic_en)
                    $fatal(1,"MMU/cache not enabled");
                if(start_cycle>=0)$fatal(1,"overlapping benchmark window");
                start_cycle=cycles;start_retired=retired_proxy;
                start_reads=scalar_reads;start_writes=scalar_writes;
                start_lines=line_requests;start_beats=line_beats;
                start_payload_ops=payload_ops;start_helper_ops=helper_ops;
            end
            if(retire && retire_pc==end_pc) begin
                if(start_cycle<0)$fatal(1,"window end without start");
                $display("WINDOW index=%0d cycles=%0d retire_proxy=%0d reads=%0d writes=%0d lines=%0d halfwords=%0d",
                    windows,cycles-start_cycle,retired_proxy-start_retired,
                    scalar_reads-start_reads,scalar_writes-start_writes,
                    line_requests-start_lines,line_beats-start_beats);
                $display("PAYLOAD_WINDOW index=%0d payload_retire_proxy=%0d helper_retire_proxy=%0d",
                    windows,payload_ops-start_payload_ops,helper_ops-start_helper_ops);
                if(payload_ops==start_payload_ops)$fatal(1,"window executed no payload");
                drain_start=cycles;drain_writes=scalar_writes;drain_index=windows;
                if(!dut.u_top.dc_writeback_busy)begin
                    $display("DRAIN index=%0d extra_cycles=0 extra_scalar_writes=0",windows);
                    drain_start=-1;
                end
                $display("TRAFFIC index=%0d code_read_words=%0d data_read_words=%0d code_write_words=%0d data_write_words=%0d pending_bus=%0d pending_write=%0d",
                    windows,cr-scr,dr-sdr,cw-scw,dw-sdw,cyc,dut.u_top.dc_writeback_busy);
                windows=windows+1;start_cycle=-1;
            end
            if(ack) begin
                in_burst<=burst;
                if(is_line) begin
                    if(!in_burst)line_requests=line_requests+1;
                    line_beats=line_beats+2;
                end
                if(we)begin
                    if(!is_line)scalar_writes=scalar_writes+1;
                    if(address>=32'h0a000000 && address<32'h0a040000)begin
                        for(lane=0;lane<4;lane=lane+1)
                            if(be[lane])ram[address[17:2]][lane*8+:8]<=wdata[lane*8+:8];
                    end else if(address==32'hf0000000)begin
                        if(wdata!==32'h50415353)$fatal(1,"guest result check failed pc=%h",retire_pc);
                        if(start_cycle>=0)$fatal(1,"unfinished benchmark window");
                        $display("RESULT windows=%0d cycles=%0d reads=%0d writes=%0d lines=%0d halfwords=%0d",
                            windows,cycles,scalar_reads,scalar_writes,line_requests,line_beats);
                        $finish;
                    end else $fatal(1,"unexpected write %h",address);
                end else begin
                    if(!is_line)scalar_reads=scalar_reads+1;
                    if(!(address<32'h40000 || in_region(address, payload_base) || (address>=32'h50300000 && address<32'h50400000) || (address>=32'h0a000000 && address<32'h0a040000)))
                        $fatal(1,"unexpected read %h",address);
                end
            end
        end
    end

    integer trace_on=0;
    integer cr=0,dr=0,cw=0,dw=0,scr=0,sdr=0,scw=0,sdw=0;
    integer drain_start=-1,drain_writes=0,drain_index=-1;
    initial begin
        if(!$value$plusargs("compare_trace=%d",trace_on))trace_on=0;
        if(!$value$plusargs("payload_base=%h",payload_base))payload_base=32'h10000000;
        if(!$value$plusargs("helper_base=%h",helper_base))helper_base=32'h50300000;
        if(!$value$plusargs("program=%s",program_file))$fatal(1,"program required");
        if(!$value$plusargs("begin_pc=%h",begin_pc) || !$value$plusargs("end_pc=%h",end_pc) ||
            begin_pc==end_pc)$fatal(1,"distinct window markers required");
        if(!$value$plusargs("i_wait=%d",i_wait))i_wait=0;
        if(!$value$plusargs("d_wait=%d",d_wait))d_wait=0;
        if(!$value$plusargs("max_cycles=%d",max_cycles))max_cycles=3000000;
        for(n=0;n<65536;n=n+1)rom[n]=0;
        for(n=0;n<65536;n=n+1)ram[n]=0;
        for(n=0;n<256;n=n+1)begin ram['h400+n]='h100+n;ram['h800+n]='h1000+n;end
        ram['h408]=32'h80ff7f01;
        for(n=0;n<65;n=n+1)ram['h4000+n*64]='h200+n;
        if(!$value$plusargs("payload=%s",payload_file) || !$value$plusargs("firmware=%s",firmware_file))
            $fatal(1,"payload/firmware files required");
        for(n=0;n<262144;n=n+1)begin payload[n]=0;firmware[n]=0;end
        $readmemh(program_file,rom);
        $readmemh(payload_file,payload);
        $readmemh(firmware_file,firmware);
        repeat(5)@(negedge clk);
        reset=0;
    end
endmodule
