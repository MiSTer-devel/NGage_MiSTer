// SPDX-License-Identifier: GPL-3.0-or-later
// A bitmap is the reference. Every invalidation clears it in a single
// clock. The DUT has to give the same answer even after generation wrap.
module tlb_trial #(
    parameter int DEPTH = 256,
    parameter bit READ_THROUGH = 0
)(output bit done);
    localparam int AW = $clog2(DEPTH);
    logic clk, rst, inv, en, we;
    logic [AW-1:0] wr, rd;
    logic [31:0] data, word;
    logic valid;
    arm925t_tlb_buffer #(.DEPTH(DEPTH), .READ_THROUGH(READ_THROUGH)) dut (
        .i_clk(clk), .i_reset(rst), .i_inv(inv), .i_clken(en), .i_wen(we),
        .i_waddr(wr), .i_raddr(rd), .i_wdata(data),
        .o_rdata_pre(word), .o_rdav_pre(valid), .o_rdata(), .o_rdav()
    );

    bit [DEPTH-1:0] present;
    logic [31:0] mem [DEPTH];
    logic [AW-1:0] lookup;
    int cycles, hits;
    task automatic tick;
        data = $urandom;
        if (en || READ_THROUGH) begin
            lookup = rd;
            if (we) begin
                present[wr] = 1;
                mem[wr] = data;
            end
        end
        if (rst || inv) present = '0;
        clk=0; #1; clk=1; #1;
        cycles++;
        if (valid !== present[lookup] || (valid && word !== mem[lookup]))
            $fatal(1, "TLB depth %0d cycle %0d slot %0d returned %b:%x, expected %b:%x",
                   DEPTH, cycles, lookup, valid, word, present[lookup], mem[lookup]);
        if (valid) hits++;
    endtask

    initial begin
        rst=1; inv=0; en=1; we=0; rd=0; wr=0; tick();
        rst=0;
        // All slots have the same generation. Let it wrap while
        // stalled with a bypassed write. Never re-fill on invalidate.
        we=1;
        for (int i=0; i<DEPTH; i++) begin
            rd=AW'(i); wr=rd; tick();
        end
        inv=1; en=0;
        repeat (DEPTH) tick();
        inv=0; en=1; we=0;
        for (int i=0; i<DEPTH; i++) begin
            rd=AW'(i); tick();
        end
        repeat (100000) begin
            rst=($urandom_range(255)==0);
            inv=($urandom_range(15)==0);
            en=1'($urandom); we=1'($urandom);
            wr=AW'($urandom);
            rd=($urandom_range(3)==0) ? wr : AW'($urandom);
            tick();
        end
        $display("TLB depth=%0d read-through=%0b: %0d checks, %0d hits", DEPTH, READ_THROUGH, cycles, hits);
        done = 1;
    end
endmodule

module tlb_buffer_tb;
    wire [5:0] done;
    for (genvar i=0; i<2; i++) begin : g_mode
        tlb_trial #(.DEPTH(32),  .READ_THROUGH(i==1)) small_set(done[3*i]);
        tlb_trial #(.DEPTH(64),  .READ_THROUGH(i==1)) medium_set(done[3*i+1]);
        tlb_trial #(.DEPTH(256), .READ_THROUGH(i==1)) large_set(done[3*i+2]);
    end
    initial begin
        wait (&done);
        $finish;
    end
endmodule
