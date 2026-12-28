#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Cycle-exact miter of rtl/upp/upp_mdi.v against its form at a git revision.

By default compare against the imported sources at c229d11. The reference is read
from git, renamed upp_mdi_ref and run on the same inputs as the module. Every output and
every register the two share is compared in every clock after the first reset edge, and the
running flag against the compare it stands for.

  mdi_miter.py                 the two alone under random stimulus: sessions as the firmware
                               runs them (the link brought up, the pointers set, request frames
                               in the ring, a memory that answers after a random wait and now
                               and then with an error, replies read) with byte writes to the
                               control word, resets and errors thrown in, and stretches of
                               plain random inputs; what was covered is printed and required
  mdi_miter.py --bench periph  the reference bound into the module's instance in an existing
  mdi_miter.py --bench top     bench (make -C sim periph / top with VBIND), so that the bench's
                               own audio scenarios run with the comparison in every clock
Options: --ref REV, --clocks N and --seed N (the first form), --build DIR,
--dut FILE (another upp_mdi.v in place of the tree's) and --only compare|invariant: for
checking that the miter catches a wrong edit.
"""
import argparse, subprocess
from pathlib import Path
ap = argparse.ArgumentParser()
ap.add_argument('--ref', default='c229d11')
ap.add_argument('--bench', choices=['periph', 'top'])
ap.add_argument('--build')
ap.add_argument('--dut')
ap.add_argument('--only', choices=['compare', 'invariant'])
ap.add_argument('--clocks', type=int, default=2000000)
ap.add_argument('--seed', type=int, default=1)
a = ap.parse_args()
root = Path(__file__).resolve().parents[2]
sim = root / 'sim/verilator.sh'
b = Path(a.build).resolve() if a.build else root / 'sim/build/docker/mdi-miter'
b.mkdir(parents=True, exist_ok=True)
ref = subprocess.check_output(['git', 'show', a.ref + ':rtl/upp/upp_mdi.v'], cwd=root, text=True)
assert ref.count('module upp_mdi (') == 1
# The reference uses today's peer, which has no unused status pin.
ref = ref.replace(',\n        .unsupported()', '')
(b / 'upp_mdi_ref.v').write_text(ref.replace('module upp_mdi (', 'module upp_mdi_ref ('))

outs = [('dout', 32), ('irq_events', 2), ('pcm_link_up', 1), ('pcm_write', 1), ('pcm_offset', 8), ('pcm_data', 32),
        ('mem_req', 1), ('mem_we', 1), ('mem_word', 8), ('mem_wdata', 32), ('mem_be', 4)]
# the registers both have, and the wires out of the two peers below them
regs = ['state', 'control', 'pointers', 'receive_ptr', 'pointers_seen', 'receive_seen', 'announced', 'announce_due',
        'elapsed', 'incoming_word', 'outgoing_word', 'word_index', 'byte_index', 'frame_bytes', 'write_index',
        'high_byte', 'reply_end', 'tx_pcm', 'announce_index',
        'rf_rx_ready', 'rf_tx_valid', 'rf_tx_last', 'pcm_rx_ready', 'pcm_tx_valid', 'pcm_tx_last']
# a peer's data byte counts while its valid is up (before its first frame the RF peer's comes from
# a header store that no reset clears, and each instance starts with contents of its own)
valid_data = [('rf_tx_valid', 'rf_tx_data'), ('pcm_tx_valid', 'pcm_tx_data')]
decl = ''.join(f'wire [{w-1}:0] {n}, g_{n};\n' for n, w in outs)
con = lambda p: ', '.join(f'.{n}({p}{n})' for n, _ in outs)
chk = ''.join(f'if ({n} !== g_{n}) begin $display("clock %0d: {n} %h, reference %h", cycle, {n}, g_{n}); $fatal(1, "MISMATCH"); end\n' for n, _ in outs)
chk += ''.join(f'if (dut.{n} !== gold.{n}) begin $display("clock %0d: register {n} %h, reference %h", cycle, dut.{n}, gold.{n}); $fatal(1, "MISMATCH"); end\n' for n in regs)
chk += ''.join(f'if (dut.{v} && dut.{n} !== gold.{n}) begin $display("clock %0d: {n} %h, reference %h", cycle, dut.{n}, gold.{n}); $fatal(1, "MISMATCH"); end\n' for v, n in valid_data)
if a.bench:
    # The reference inside each upp_mdi instance of an existing bench.
    ins = [('clk', 1), ('reset', 1), ('tick', 1), ('wr', 1), ('reg_sel', 2), ('din', 32), ('sel', 4), ('pcm_status', 20),
           ('mem_rdata', 32), ('mem_ack', 1), ('mem_err', 1)]
    widths = {'state': 4, 'control': 32, 'pointers': 32, 'receive_ptr': 32, 'elapsed': 5, 'incoming_word': 16, 'outgoing_word': 16,
              'word_index': 16, 'byte_index': 17, 'frame_bytes': 17, 'write_index': 8, 'high_byte': 8, 'announce_index': 2}
    ports = ins + outs + [(n, widths.get(n, 1)) for n in regs] + [(n, 8) for _, n in valid_data] + [('running_q', 1)]
    bad = lambda cond, n, g: (f'            if ({cond}) begin $display("%m: {n} %h, reference %h, after %0d clocks", {n}, {g}, n_cmp); '
                              f'$fatal(1, "upp_mdi differs from its reference"); end\n')
    sv = ('// Made by sim/harness/mdi_miter.py: upp_mdi at ' + a.ref + ' beside each upp_mdi instance.\n'
          'module mdi_shadow (\n' + ',\n'.join(f'    input wire [{w-1}:0] {n}' for n, w in ports) + '\n);\n'
          + ''.join(f'    wire [{w-1}:0] g_{n};\n' for n, w in outs)
          + '    upp_mdi_ref gold (' + ', '.join(f'.{n}({n})' for n, _ in ins) + ', ' + ', '.join(f'.{n}(g_{n})' for n, _ in outs) + ');\n'
          + """    reg armed = 1'b0;
    longint n_cmp = 0, n_up = 0, n_run = 0, n_req = 0, n_pcm_wr = 0, n_cw = 0;
    always @(posedge clk) begin
        if (reset) armed <= 1'b1;
        if (armed) begin
            n_cmp <= n_cmp + 1;
            if (pcm_link_up) n_up <= n_up + 1;
            if (running_q) n_run <= n_run + 1;
            if (mem_req) n_req <= n_req + 1;
            if (pcm_write) n_pcm_wr <= n_pcm_wr + 1;
            if (wr && reg_sel == 0 && !reset) n_cw <= n_cw + 1;
"""
          + ''.join(bad(f'{n} !== g_{n}', n, f'g_{n}') for n, _ in outs)
          + ''.join(bad(f'{n} !== gold.{n}', n, f'gold.{n}') for n in regs)
          + ''.join(bad(f'{v} && {n} !== gold.{n}', n, f'gold.{n}') for v, n in valid_data)
          + """            if (running_q !== (control[15:0] == 16'h0500)) begin
                $display("%m: running_q %b with control %h", running_q, control); $fatal(1, "upp_mdi: running_q is not the compare");
            end
        end
    end
    final $display("%m: %0d clocks compared with the reference; running in %0d, the link up in %0d, memory requested in %0d, control writes %0d, writes to the renderer %0d",
                   n_cmp, n_run, n_up, n_req, n_cw, n_pcm_wr);
endmodule
bind upp_mdi mdi_shadow shadow (.*);
""")
    (b / 'mdi_shadow.sv').write_text(sv)
    cmd = ['make', '-C', str(root / 'sim'), a.bench, f'BUILD={b}', f'VBIND={b / "mdi_shadow.sv"} {b / "upp_mdi_ref.v"}']
    with (b / f'{a.bench}.log').open('w') as f:
        r = subprocess.run(cmd, stdout=f, stderr=subprocess.STDOUT)
    log = (b / f'{a.bench}.log').read_text().splitlines()
    print('\n'.join(l for l in log if '.shadow: ' in l or '%Fatal' in l or l.endswith('all checks passed') or l.endswith(' clocks')))
    raise SystemExit(r.returncode)

tb = r'''
module mdi_miter;
    logic clk = 0, reset = 1, tick = 0, wr = 0, mem_ack = 0, mem_err = 0;
    logic [1:0] reg_sel = 0;
    logic [31:0] din = 0, mem_rdata = 0;
    logic [3:0] sel = 0;
    logic [19:0] pcm_status = 0;
''' + decl + f'''
    upp_mdi dut (.clk(clk), .reset(reset), .tick(tick), .wr(wr), .reg_sel(reg_sel), .din(din), .sel(sel),
        .pcm_status(pcm_status), .mem_rdata(mem_rdata), .mem_ack(mem_ack), .mem_err(mem_err), {con('')});
    upp_mdi_ref gold (.clk(clk), .reset(reset), .tick(tick), .wr(wr), .reg_sel(reg_sel), .din(din), .sel(sel),
        .pcm_status(pcm_status), .mem_rdata(mem_rdata), .mem_ack(mem_ack), .mem_err(mem_err), {con('g_')});
''' + r'''
    integer rng, cycle = 0;
    logic do_cmp = 1, do_inv = 1;
    longint CLOCKS;
    // what happened
    longint n_enter = 0, n_enter_byte = 0, n_exit_lo = 0, n_exit_hi = 0, n_b2b = 0, n_reset_run = 0, n_err_run = 0,
            n_req = 0, n_rx = 0, n_tx = 0, n_ann = 0, n_up = 0, n_pcm_wr = 0, n_cw = 0, n_run = 0;
    logic prev_cw = 0;
    // the ring: 250 halfwords each way in 250 words (the firmware's side writes it directly here)
    logic [31:0] ring [0:255];
    // the memory's answer: after a wait, an acknowledge or, now and then, an error
    logic coherent = 1;
    integer wait_n = 0, lat = 0;
    logic ans_ack = 0, ans_err = 0;
    logic [31:0] ans_data = 0;

    function automatic integer rnd(input integer n);   // 0 .. n-1
        rnd = $unsigned($random(rng)) % n;
    endfunction

    task automatic step;
        logic [31:0] mask, nxt;
        logic cw, was, hit;
        #1;
        if (do_cmp) begin
''' + chk + r'''
        end
        if (do_inv && dut.running_q !== (dut.control[15:0] == 16'h0500)) begin
            $display("clock %0d: running_q %b with control %h", cycle, dut.running_q, dut.control); $fatal(1, "INVARIANT");
        end
        mask = {{8{sel[3]}}, {8{sel[2]}}, {8{sel[1]}}, {8{sel[0]}}};
        nxt = (gold.control & ~mask) | (din & mask);
        cw = wr && reg_sel == 0 && !reset;
        was = gold.control[15:0] == 16'h0500;
        hit = nxt[15:0] == 16'h0500;
        if (cw) n_cw++;
        if (was) n_run++;
        if (cw && !was && hit) begin n_enter++; if (sel[1:0] == 2'b01 || sel[1:0] == 2'b10) n_enter_byte++; end
        if (cw && was && !hit && sel[1:0] == 2'b01) n_exit_lo++;
        if (cw && was && !hit && sel[1:0] == 2'b10) n_exit_hi++;
        if (cw && prev_cw) n_b2b++;
        prev_cw = cw;
        if (reset && was) n_reset_run++;
        if (mem_err && was && !reset) n_err_run++;
        if (mem_req) n_req++;
        if (pcm_link_up) n_up++;
        if (pcm_write) n_pcm_wr++;
        if (!reset && was && !mem_err && dut.pointer_valid) begin
            if ((dut.state == 2 || dut.state == 3) && dut.peer_rx_ready && dut.peer_rx_last) n_rx++;
            if (dut.state == 6 && mem_ack && dut.reply_end) n_tx++;
            if (dut.state == 7 && mem_ack && dut.announce_index == 3) n_ann++;
        end
        // the memory, from this clock's request
        if (coherent) begin
            if (ans_ack || ans_err || !mem_req) begin
                wait_n = 0;
                ans_ack = 0; ans_err = 0;
            end else if (wait_n >= lat) begin
                if (rnd(400) == 0) ans_err = 1; else ans_ack = 1;
                ans_data = ring[mem_word];
                if (mem_we && ans_ack)
                    for (int i = 0; i < 4; i++) if (mem_be[i]) ring[mem_word][8*i +: 8] = mem_wdata[8*i +: 8];
                lat = rnd(8) == 0 ? rnd(40) : rnd(4);
                wait_n = 0;
            end else wait_n++;
        end else begin
            ans_ack = rnd(3) == 0; ans_err = rnd(40) == 0; ans_data = $random(rng);
            if (rnd(2) == 0) ans_data[15:0] = 16'(rnd(16));       // short frames end
            if (rnd(2) == 0) ans_data[31:16] = 16'(rnd(16));
        end
        clk = 1; #1;
        mem_ack = ans_ack; mem_err = ans_err; mem_rdata = ans_data;
        wr = 0; reset = 0; tick = 0;
        #1; clk = 0;
        cycle++;
    endtask

    task automatic write(input [1:0] r, input [31:0] d, input [3:0] s);
        reg_sel = r; din = d; sel = s; wr = 1;
        step();
    endtask
    task automatic idle(input integer n);
        repeat (n) begin
            tick = rnd(6) == 0;
            if (rnd(50) == 0) pcm_status = $random(rng);
            step();
        end
    endtask
    // a byte of the control word's low half: the running value's, or not
    function automatic [7:0] lo_byte; lo_byte = rnd(3) == 0 ? 8'($random(rng)) : 8'h00; endfunction
    function automatic [7:0] hi_byte; hi_byte = rnd(3) == 0 ? 8'($random(rng)) : 8'h05; endfunction
    task automatic control_write;   // one write to the control word, in one of its shapes
        case (rnd(8))
            0: write(0, {16'($random(rng)), 16'h0500}, rnd(2) == 0 ? 4'b0011 : 4'b1111);
            1: write(0, {24'($random(rng)), lo_byte()}, 4'b0001);
            2: write(0, {16'($random(rng)), hi_byte(), 8'($random(rng))}, 4'b0010);
            3: write(0, $random(rng), 4'(rnd(4) << 2));                    // the high half or nothing
            4: write(0, {16'($random(rng)), hi_byte(), lo_byte()}, 4'(rnd(16)));
            5: write(0, $random(rng), 4'(rnd(16)));
            6: begin write(0, {24'd0, 8'($random(rng) | 1)}, 4'b0001); write(0, 32'd0, 4'b0001); end      // leaves and comes back, back to back
            7: begin write(0, {16'd0, 8'($random(rng) | 2), 8'd0}, 4'b0010); write(0, 32'h0000_0500, 4'b0010); end
        endcase
    endtask
    task automatic enter;           // the link up, by one write or a byte at a time
        case (rnd(4))
            0: write(0, 32'h0000_0500, 4'b0011);
            1: begin write(0, 32'h0000_0500, 4'b0010); idle(rnd(3)); write(0, 32'h0000_0500, 4'b0001); end
            2: begin write(0, 32'h0000_0500, 4'b0001); idle(rnd(3)); write(0, 32'h0000_0500, 4'b0010); end
            3: begin write(0, 32'h0000_05A5, 4'b0011); write(0, 32'h0000_0000, 4'b0001); end
        endcase
    endtask

    integer head;
    task automatic push(input integer n, input [15:0] w [0:11]);
        for (int i = 0; i < n; i++) begin
            if (head[0]) ring[head >> 1][31:16] = w[i]; else ring[head >> 1][15:0] = w[i];
            head = (head + 1) % 250;
        end
        write(1, {16'd0, 16'(head)}, 4'b0011);
    endtask
    task automatic frame;
        logic [15:0] w [0:11];
        case (rnd(7))
            0: begin w = '{16'h127C, 16'h00F1, 16'h0006, 16'h2600, 16'h20A0, 16'h0200, 0, 0, 0, 0, 0, 0}; push(6, w); end
            1: begin w = '{16'h127C, 16'h00E8, 16'h0012, 16'h014C, 16'h0020, 16'h8202, 16'h0020, 16'h0A06, 16'h1000, 16'h0A06, 16'h3BC0, 16'h0046}; push(12, w); end
            2: begin w = '{16'h127C, 16'h00E8, 16'h0008, 16'h014C, 16'h0023, 16'h0002, 16'h0020, 0, 0, 0, 0, 0}; push(7, w); end
            3: begin w = '{16'h127C, 16'h00E8, 16'h0008, 16'h014C, 16'h0027, 16'h0001, 16'h0010, 0, 0, 0, 0, 0}; push(7, w); end
            4: begin w = '{16'h127C, 16'h00E8, 16'h0004, 16'h014C, 16'h002A, 0, 0, 0, 0, 0, 0, 0}; push(5, w); end
            5: begin w = '{16'h127C, 16'h00E8, 16'h0012, 16'h014C, 16'h0020, 16'h8202, 16'h15E0, 16'h0A06, 16'h1000, 16'h0A06, 16'h3BC0, 16'h0046}; push(12, w); end
            6: begin
                for (int i = 0; i < 12; i++) w[i] = $random(rng);
                w[2] = 16'(2 * rnd(5)); push(3 + w[2] / 2, w);
            end
        endcase
    endtask
    task automatic session;
        integer n, h;
        coherent = 1;
        if (rnd(3) == 0) begin reset = 1; step(); end
        else write(0, {16'd0, 16'($random(rng) | 1)}, 4'b0011);      // down first: the state machine starts over
        h = rnd(250);
        head = h;
        write(1, {16'(h), 16'(h)}, 4'b1111);
        h = rnd(250);
        write(2, {16'(h), 16'(h)}, 4'b1111);
        enter();
        n = 400 + rnd(3000);
        while (n > 0) begin
            case (rnd(40))
                0, 1, 2, 3: frame();
                4, 5, 6: write(2, {dut.receive_ptr[15:0], 16'd0}, 4'b1100);       // the replies read
                7: if (rnd(4) == 0) begin control_write(); if (rnd(2) == 0) enter(); end
                8: if (rnd(8) == 0) begin reset = 1; step(); end
                9: if (rnd(4) == 0) write(rnd(4), $random(rng), 4'(rnd(16)));
                default: idle(1 + rnd(60));
            endcase
            n -= 20;
        end
    endtask
    task automatic noise;
        coherent = 0;
        repeat (200 + rnd(2000)) begin
            wr = rnd(4) == 0; reg_sel = 2'(rnd(4)); sel = 4'(rnd(16));
            din = $random(rng);
            if (rnd(2) == 0) din[15:0] = {hi_byte(), lo_byte()};
            if (reg_sel != 0 && rnd(2) == 0) din = {8'd0, 8'(rnd(250)), 8'd0, 8'(rnd(250))};
            if (rnd(3) == 0) begin reg_sel = 0; end
            tick = rnd(4) == 0; reset = rnd(500) == 0;
            pcm_status = $random(rng);
            step();
        end
        coherent = 1; ans_ack = 0; ans_err = 0; wait_n = 0;
        step();
    endtask

    initial begin
        if (!$value$plusargs("clocks=%d", CLOCKS)) CLOCKS = 2000000;
        if (!$value$plusargs("seed=%d", rng)) rng = 1;
        if ($test$plusargs("only_invariant")) do_cmp = 0;
        if ($test$plusargs("only_compare")) do_inv = 0;
        for (int i = 0; i < 256; i++) ring[i] = $random(rng);
        // the first reset edge: nothing is compared before it
        reset = 1; clk = 0; #1; clk = 1; #1; clk = 0; reset = 1;
        step();
        while (cycle < CLOCKS) if (rnd(4) == 0) noise(); else session();
        $display("%0d clocks compared; running in %0d, the link up in %0d, memory requested in %0d", cycle, n_run, n_up, n_req);
        $display("control writes %0d (back to back %0d): into running %0d (by one byte %0d), out by the low byte %0d, by the high byte %0d",
                 n_cw, n_b2b, n_enter, n_enter_byte, n_exit_lo, n_exit_hi);
        $display("reset while running %0d, memory error while running %0d", n_reset_run, n_err_run);
        $display("frames received %0d, replies sent %0d, announcements %0d, writes to the renderer %0d", n_rx, n_tx, n_ann, n_pcm_wr);
        if (!(n_enter > 100 && n_enter_byte > 100 && n_exit_lo > 100 && n_exit_hi > 100 && n_b2b > 100 && n_reset_run > 100 &&
              n_err_run > 100 && n_req > 1000 && n_rx > 100 && n_tx > 100 && n_ann > 10 && n_pcm_wr > 100)) $fatal(1, "COVERAGE");
        $display("PASS: upp_mdi equals its reference in every clock");
        $finish;
    end
endmodule
'''
(b / 'tb.sv').write_text(tb)
rtl = root / 'rtl/upp'
args = [sim, 'verilator', '--binary', '--timing', '--assert', '-Wno-fatal', '-Wno-lint', '-Wno-style', '--x-assign', 'unique', '--x-initial', 'unique',
        '--top-module', 'mdi_miter', '-j', '6', '--Mdir', str(b / 'obj'), str(b / 'tb.sv'), str(b / 'upp_mdi_ref.v'),
        a.dut or str(rtl / 'upp_mdi.v'), str(rtl / 'upp_mdi_peer.v'), str(rtl / 'upp_dsp_pcm.v')]
with (b / 'build.log').open('w') as f:
    r = subprocess.run(args, stdout=f, stderr=subprocess.STDOUT)
if r.returncode:
    print((b / 'build.log').read_text()[-3000:]); raise SystemExit('build failed')
with (b / 'run.log').open('w') as f:
    r = subprocess.run([sim, str(b / 'obj/Vmdi_miter'), f'+clocks={a.clocks}', f'+seed={a.seed}', f'+verilator+seed+{a.seed}', '+verilator+rand+reset+2'] + ([f'+only_{a.only}'] if a.only else []),
                       stdout=f, stderr=subprocess.STDOUT)
print((b / 'run.log').read_text()[-3000:])
raise SystemExit(r.returncode)
