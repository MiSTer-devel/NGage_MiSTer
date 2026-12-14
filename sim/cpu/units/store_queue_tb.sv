// SPDX-License-Identifier: GPL-3.0-or-later
// A shifting FIFO is the reference for the posted store ring. Observe
// the current status and the next bus beat before each rising edge.
module store_queue_tb;
    logic clk, reset, push, take, full, busy, cyc;
    logic [67:0] word_in;
    logic [31:0] address, data;
    logic [3:0] ben;
    logic [67:0] reference [0:15];
    integer count, full_hits, exchanges, drained, posted;

    arm925t_store_queue dut(
        .i_clk(clk), .i_reset(reset), .i_push(push), .i_take(take),
        .i_address(word_in[67:36]), .i_data(word_in[35:4]), .i_ben(word_in[3:0]),
        .o_full(full), .o_busy(busy), .o_cyc_nxt(cyc),
        .o_address_nxt(address), .o_data_nxt(data), .o_ben_nxt(ben));

    task automatic step(input logic clear_queue, add_word, pop_word);
        reset = clear_queue;
        push = !reset && add_word && count < 16;
        take = !reset && pop_word && count != 0;
        word_in = {$urandom, $urandom, 4'($urandom)};
        #5;
        if (!reset) begin
            assert (full === (count == 16) && busy === (count != 0))
                else $fatal(1,"queue status");
            assert (cyc === (count > (take ? 1 : 0)))
                else $fatal(1,"next bus cycle");
            if (cyc)
                assert ({address, data, ben} === reference[take ? 1 : 0])
                    else $fatal(1,"next bus payload");
            if (full) full_hits++;
            if (take && push && count == 1) exchanges++;
            if (take && !push && count == 1) drained++;
        end
        clk = 1;
        if (reset) count = 0;
        if (take) begin
            count--;
            for (int j=0; j<count; j++) reference[j] = reference[j+1];
        end
        if (push) begin
            reference[count] = word_in;
            count++;
            posted++;
        end
        #5; clk = 0;
    endtask

    initial begin
        clk = 0; count = 0;
        full_hits = 0; exchanges = 0; drained = 0; posted = 0;
        step(1,0,0);
        repeat (32) step(0,1,0);
        repeat (32) step(0,0,1);
        repeat (64) step(0,1,1);
        repeat (200000) step($urandom % 503 == 0, 1'($urandom), 1'($urandom));
        repeat (17) step(0,0,1);
        assert (posted > 50000 && full_hits > 500 && exchanges > 500 && drained > 500)
            else $fatal(1,"insufficient queue coverage");
        $display("PASS: %0d stores, %0d full, %0d one-word exchanges, %0d drains",
                 posted, full_hits, exchanges, drained);
        $finish;
    end
endmodule
