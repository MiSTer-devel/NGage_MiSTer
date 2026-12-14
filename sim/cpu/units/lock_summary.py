#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Prove the cache's single live load and all three lock queries.

Check the implemented miss FSM with arbitrary requests, wait lengths,
response data, victims and owner changes. The CPU can read or write in
one clock. A new lock can replace a returning one on the same edge.
"""

from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[3]
source = (root / 'rtl/cpu/arm925t_gen.v').read_text()
start = source.index('module arm925t_dcache_fsm (')
fsm = source[start:source.index('endmodule', start)]
out = root / 'sim/cpu/build/lock-summary'
out.mkdir(parents=True, exist_ok=True)
proof = """
reg [63:0] bitmap;
reg [5:0] owner, held;
reg initialized = 0;
always @(posedge i_clk) begin
    initialized <= 1;
    owner <= i_lock_owner_move ? i_lock_owner_advance : i_lock_owner_hold;
    held <= i_lock_owner_hold;
    bitmap <= i_reset ? 0 : (bitmap & ~o_reg_idx) |
                            (lock_set_nxt ? 64'd1 << i_reg_idx_bin : 64'd0);
end

// A load owns its destination while cleaning a victim before fetch
// and until the critical beat is taken. A deferred clean happens
// after fetch. A 16-byte fill starts with the requested word.
wire [31:0] critical = CACHE_LINE == 16 ? 0 : address[$clog2(CACHE_LINE)-1:2];
wire waiting = !wr && ((state_ff[CLEAN_SINGLE] && !defer_writeback) ||
                       (state_ff[FETCH_SINGLE] && adr_ctr_ff <= critical));
always @* begin
    assume (!i_rd || !i_wr);
    assume (initialized || i_reset);
    if (initialized) begin
        assert ($onehot(state_ff));
        if (state_ff[CLEAN_SINGLE] || state_ff[FETCH_SINGLE])
            assert (beat_cur_ok);
        if (state_ff[CLEAN_SINGLE] && o_wb_stb_ff)
            assert (o_wb_cti_ff == cti_cur);
        // A clean before fetch drains a dirty physical synonym.
        // Any dirty victim still pending after fetch is deferred.
        if ((state_ff[FETCH_SINGLE] || state_ff[UNLOCK_REG]) && o_writeback_busy)
            assert (defer_writeback);
        assert (retain_lock == waiting);
        assert (!lock_set_nxt || !retain_lock);
        assert (!critical_take || retain_lock);
        assert (!o_returning || o_lock_any);
        assert (o_reg_idx == (o_returning ? bitmap : 0));
        assert (bitmap == (o_lock_any ? 64'd1 << o_lock_tag : 64'd0));
        assert (o_lock_any == (|bitmap));
        assert (o_lock_owner == bitmap[owner]);
        assert (o_lock_return == bitmap[held]);
    end
end
endmodule
"""
(out / 'proof.v').write_text(fsm + proof)
for line in (16, 32):
    command = 'read_verilog -formal -sv proof.v; '
    command += f'chparam -set CACHE_LINE {line} arm925t_dcache_fsm; '
    command += 'prep -top arm925t_dcache_fsm; flatten; chformal -lower; '
    command += 'memory_map; opt -full; '
    command += 'sat -seq 2 -tempinduct -maxsteps 4 -set-assumes -prove-asserts -verify'
    with (out / f'proof-{line}.log').open('w') as log:
        subprocess.run(['yosys', '-p', command], cwd=out, stdout=log,
                       stderr=subprocess.STDOUT, check=True)
    print(f'PASS: {line}-byte fills have one load owner and match the bitmap on every edge')
