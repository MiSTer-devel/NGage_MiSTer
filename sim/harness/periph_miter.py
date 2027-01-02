#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Cycle-exact miter of rtl/upp/upp_periph.sv, upp_simif.v and upp_euart.v against a git revision.

By default compare against the imported sources at c229d11. The reference is read
from git and renamed upp_periph_ref / upp_simif_ref / upp_euart_ref.
A shadow module, bound into every upp_periph instance, runs it on the same
inputs and stops the run at any difference, in every clock after the first reset edge, in

  - every output of upp_periph (p_rdata, with rd_q, from the storage's first full clear on:
    the block RAM starts with contents of its own in each instance);
  - done, wr, rd, cnt, rdy_q, rd_q, dma_hit_q, off_q, init_busy, clock_control;
  - held decodes against live ones after the first clock of each access;
  - the strobes into the sub-blocks, found in the reference's instantiations (storage.we and
    every instance's wr, rd, write, commit, claim, ready, alarm_irq_clear).

The equivalence stands on the peripheral bus's protocol (rtl/upp/upp_bus.sv): the payload
(p_addr, p_we, p_be, p_wdata) changes only on the edge at which p_sel rises. The shadow
asserts that too. It counts what was covered and prints it at the end.

  periph_miter.py                 the block alone under a random driver that keeps the
                                  protocol: accesses to every decoded range and to the SIM's
                                  and the EUART's own addresses, in every lane pattern, one
                                  clock or more apart; nem4 toggling (also inside accesses),
                                  resets, random values on every other input. The coverage is
                                  required: above all the first clocks of accesses in which a
                                  held decode is still the previous access's.
  periph_miter.py --violate       the same driver changing the payload inside accesses, with
                                  the protocol assertion off: it must end in a mismatch
                                  (--violate --protocol shows the assertion instead)
  periph_miter.py --bench periph  the shadow bound into the existing bench (make -C sim periph
  periph_miter.py --bench top     / top with VBIND), whose bus and scenarios then drive it
Options: --ref REV, --clocks N, --seed N, --init 0|1|2 (power-up contents: all zero, all
one, or random; random ones differ in the two instances in registers no reset reaches, the
DMA's address for one, and end the run at once; default 0), --build DIR,
--dut FILE / --dut-simif FILE / --dut-euart FILE (another source in place of the tree's: for
checking that the miter catches a wrong edit; give each variant a build folder of its own).
"""
import argparse, re, subprocess
from pathlib import Path
ap = argparse.ArgumentParser()
ap.add_argument('--ref', default='c229d11')
ap.add_argument('--bench', choices=['periph', 'top'])
ap.add_argument('--build')
ap.add_argument('--dut')
ap.add_argument('--dut-simif')
ap.add_argument('--dut-euart')
ap.add_argument('--violate', action='store_true')
ap.add_argument('--protocol', action='store_true', help='with --violate: leave the protocol assertion on')
ap.add_argument('--clocks', type=int, default=3000000)
ap.add_argument('--seed', type=int, default=1)
ap.add_argument('--init', choices=['0', '1', '2'], default='0')
a = ap.parse_args()
root = Path(__file__).resolve().parents[2]
sim = root / 'sim/verilator.sh'
b = Path(a.build).resolve() if a.build else root / 'sim/build/docker/periph-miter'
b.mkdir(parents=True, exist_ok=True)
show = lambda f: subprocess.check_output(['git', 'show', f'{a.ref}:rtl/upp/{f}'], cwd=root, text=True)

# ------------------------------------------------------------------ the reference, renamed
def renamed(text, pairs):
    for old, new in pairs:
        assert text.count(old) == 1, old
        text = text.replace(old, new)
    return text
ref = renamed(show('upp_periph.sv'), [('module upp_periph #(', 'module upp_periph_ref #('),
                                      ('\tupp_simif simif (', '\tupp_simif_ref simif ('),
                                      ('\tupp_euart euart1 (', '\tupp_euart_ref euart1 (')])
# Both sides use today's UIF and timers. Keep the old 64 Hz MDI wire.
if '.nos_tick(nos_tick)' in ref:
    ref = renamed(ref, [('.nos_tick(nos_tick)', '.mdi_tick(nos_tick), .sleep_tick(sleep_tick)'),
                        ('upp_timers #(', 'logic sleep_tick;\n\tupp_timers #('),
                        ('.acc(access_word && s_tmr)', '.sleep_tick(sleep_tick), .acc(access_word && s_tmr)')])
# The reference instantiates today's LCD and SIM. Drop their retired monitor pins.
ref = ref.replace('\t\t.active(lcd_active),\n', '').replace('\t\t.overflow(),\n', '')
(b / 'upp_periph_ref.sv').write_text(ref)
(b / 'upp_simif_ref.v').write_text(renamed(show('upp_simif.v'), [('module upp_simif (', 'module upp_simif_ref (')]))
(b / 'upp_euart_ref.v').write_text(renamed(show('upp_euart.v'), [('module upp_euart (', 'module upp_euart_ref (')]))
refs = [b / 'upp_periph_ref.sv', b / 'upp_simif_ref.v', b / 'upp_euart_ref.v']

# ------------------------------------------------------------------ its ports, parameters and strobes
head = ref[ref.index('module upp_periph_ref #('):]
head = head[:head.index('\n);') + 3]
params = re.findall(r'^\s*parameter\s+int\s+(\w+)\s*=', head, re.M)
ports = [(d, w.strip(), n) for d, w, n in re.findall(r'^\s*(input|output)\s+(?:logic|wire)\s*(\[[^\]]+\])?\s*(\w+)\s*,?', head, re.M)]
assert len(params) == head.count('parameter') > 0 and len(ports) > 80 and ports[0][2] == 'clk', (len(params), len(ports))
assert len(re.findall(r'^\s*(?:input|output)\b', head, re.M)) == len(ports), 'a port the pattern does not read'
ports = [p for p in ports if p[2] not in ('lcd_active', 'sti_addr')]
ins = [p for p in ports if p[0] == 'input']
outs = [p for p in ports if p[0] == 'output']
# the instances of the reference and, of their ports, the strobes
STROBES = ('wr', 'rd', 'write', 'commit', 'claim', 'ready', 'alarm_irq_clear')
strobes = []
inst = None
for line in ref.splitlines():
    m = re.match(r'^\t(?:\w+)\b[^;]*?\b(\w+) \($', line) or re.match(r'^\t\t[^;]*\)\) (\w+) \($', line)
    if m and not line.startswith('\tmodule'):
        inst = m.group(1)
    elif line == '\t);':
        inst = None
    elif inst:
        m = re.match(r'^\t\t\.(\w+)\(', line)
        if m and (m.group(1) in STROBES or (inst, m.group(1)) == ('storage', 'we')):
            strobes.append((inst, m.group(1)))
want = {('storage', 'we'), ('intc', 'wr'), ('timers', 'wr'), ('dma', 'wr'), ('mmc', 'wr'), ('mmc', 'rd'), ('lcdif', 'wr'),
        ('lcdif', 'rd'), ('mdi', 'wr'), ('uif', 'wr'), ('genio', 'wr'), ('nem4_keypad', 'write'), ('cbus', 'wr'),
        ('cbus', 'alarm_irq_clear'), ('simif', 'commit'), ('simif', 'claim'), ('euart1', 'commit'), ('euart1', 'claim'),
        ('euart1', 'ready')}
assert want <= set(strobes), want - set(strobes)
# the module's own signals that are compared, and the held decodes with the live ones they stand for
own = [('done', ''), ('wr', ''), ('rd', ''), ('cnt', '[1:0]'), ('rdy_q', ''), ('rd_q', '[31:0]'), ('dma_hit_q', ''),
       ('off_q', '[11:0]'), ('init_busy', ''), ('clock_control', '[31:0]')]
held = [('h_in_c1', 'in_c1'), ('h_pg20', 'pg20'), ('h_be32', 'be32'), ('h_be16', 'be16'),
        ('h_sz32', '(s_intc || s_dma || s_tmr || s_lcd || s_date)'), ('h_sz16', '(s_ctsi || s_kp)'),
        ('h_intc', 's_intc'), ('h_tmr', 's_tmr'), ('h_mmc', 's_mmc'), ('h_lcd', 's_lcd'), ('h_cbus', 's_cbus'),
        ('h_mdi', 's_mdi'), ('h_genio', 's_genio'), ('h_sti', 's_sti'),
        ('h_ctsi_kp_wr', '(s_ctsi || s_kp || s_cal_window || s_nos_timer)')]
live = lambda e: re.sub(r'\b(in_c1|pg20|be32|be16|s_\w+)\b', r'gold.\1', e)
# the selects an access is counted under (the reference's own decodes)
sel = [('intc', 'gold.s_intc'), ('timers', 'gold.s_tmr'), ('dma', 'gold.s_dma'), ('mmc', 'gold.s_mmc'), ('lcd', 'gold.s_lcd'),
       ('mdi', 'gold.s_mdi'), ('genio', 'gold.s_genio'), ('cbus', 'gold.s_cbus'),
       ('uif', '(gold.s_ctsi || gold.s_kp || gold.s_cal_counter || gold.s_cal_window || gold.s_nos_timer)'),
       ('sti', 'gold.s_sti'), ('date', 'gold.s_date'), ('sim', 'gold.simif_claim'), ('euart', 'gold.euart_claim')]

bad = lambda cond, n, g: (f'            if ({cond}) begin $display("%m: {n} %h, reference %h, after %0d clocks", {n}, {g}, n_cmp); '
                          f'$fatal(1, "upp_periph differs from its reference"); end\n')
W = lambda w: (w + ' ') if w else ''
sv = ('// Made by sim/harness/periph_miter.py: upp_periph at ' + a.ref + ' beside each upp_periph instance.\n'
      'module periph_shadow #(\n' + ',\n'.join(f'    parameter int {p} = 0' for p in params) + '\n) (\n'
      + ',\n'.join(f'    input wire {W(w)}{n}' for _, w, n in ports) + ',\n'
      + ',\n'.join(f'    input wire {W(w)}{n}' for n, w in own) + ',\n'
      + f'    input wire [{len(held) - 1}:0] x_held,\n'
      + ',\n'.join(f'    input wire x_{i}_{p}' for i, p in strobes) + ',\n'
      + '    input wire x_sim_hit, x_sim_hit_q, x_eu_hit, x_eu_hit_q, x_eu_txw, x_eu_txw_q, x_eu_rxr, x_eu_rxr_q\n);\n'
      + ''.join(f'    wire {W(w)}g_{n};\n' for _, w, n in outs)
      + '    upp_periph_ref #(' + ', '.join(f'.{p}({p})' for p in params) + ') gold ('
      + ', '.join(f'.{n}({n})' for _, _, n in ins) + ', ' + ', '.join(f'.{n}(g_{n})' for _, _, n in outs) + ');\n'
      + f'    wire [{len(held) - 1}:0] live = {{' + ', '.join(live(e) for _, e in held) + '};\n'
      + """    // the protocol the equivalence stands on: the payload changes only where p_sel rises
    reg protocol = 1'b1;
    initial if ($test$plusargs("periph_no_protocol")) protocol = 1'b0;
    reg p_sel_d = 1'b0, nem4_d = 1'b0, had = 1'b0;
    reg [64:0] pay_d;
    wire [64:0] pay = {p_addr, p_we, p_be, p_wdata};
    reg armed = 1'b0, seen_busy = 1'b0, cleared = 1'b0;
    longint n_cmp = 0, n_acc = 0, n_wr = 0, n_rd = 0, n_drop = 0, n_wait = 0, n_b2b = 0, n_nem4_mid = 0, n_reset_mid = 0,
            n_first_w = 0, n_first_r = 0, n_stale_w = 0, n_stale_r = 0, n_stale_sim = 0, n_stale_eu = 0, n_storage_w = 0,
            n_euart_full = 0, n_sim_busy = 0;
    longint low = 0, age = 0;
"""
      + ''.join(f'    longint n_{n}_w = 0, n_{n}_r = 0;\n' for n, _ in sel)
      + """    wire first = p_sel && gold.cnt == 2'd0;
    always @(posedge clk) begin
        if (protocol && p_sel_d && p_sel && pay !== pay_d) begin
            $display("%m: payload %h after %h with p_sel up, after %0d clocks", pay, pay_d, n_cmp);
            $fatal(1, "upp_periph: the payload changed inside an access");
        end
        p_sel_d <= p_sel; pay_d <= pay; nem4_d <= nem4;
        if (reset) armed <= 1'b1;
        if (armed && gold.init_busy) seen_busy <= 1'b1;
        if (armed && seen_busy && !gold.init_busy) cleared <= 1'b1;
        if (armed) begin
            n_cmp <= n_cmp + 1;
            // what the run covered (the reference's own view of each access)
            age <= p_sel ? age + 1 : 0;
            low <= p_sel ? 0 : low + 1;
            if (p_sel && !p_sel_d) begin
                n_acc <= n_acc + 1; had <= 1'b1;
                if (had && low == 1) n_b2b <= n_b2b + 1;
            end
            if (p_sel && p_sel_d && nem4 != nem4_d) n_nem4_mid <= n_nem4_mid + 1;
            if (p_sel && reset) n_reset_mid <= n_reset_mid + 1;
            if (first && !reset) begin
                if (p_we) n_first_w <= n_first_w + 1; else n_first_r <= n_first_r + 1;
                if (x_held != live) begin if (p_we) n_stale_w <= n_stale_w + 1; else n_stale_r <= n_stale_r + 1; end
                if (x_sim_hit_q != x_sim_hit) n_stale_sim <= n_stale_sim + 1;
                if ({x_eu_hit_q, x_eu_txw_q, x_eu_rxr_q} != {x_eu_hit, x_eu_txw, x_eu_rxr}) n_stale_eu <= n_stale_eu + 1;
            end
            if (p_sel && gold.euart_claim && !gold.euart_ready) n_euart_full <= n_euart_full + 1;
            if (p_sel && gold.simif_claim && gold.simif_busy) n_sim_busy <= n_sim_busy + 1;
            if (gold.storage.we && !gold.init_busy) n_storage_w <= n_storage_w + 1;
            if (gold.done) begin
                if (p_we) n_wr <= n_wr + 1; else n_rd <= n_rd + 1;
                if (!gold.size_ok) n_drop <= n_drop + 1;
                if (p_we ? age > 1 : age > 2) n_wait <= n_wait + 1;
"""
      + ''.join(f'                if (gold.size_ok && {e}) begin if (p_we) n_{n}_w <= n_{n}_w + 1; else n_{n}_r <= n_{n}_r + 1; end\n' for n, e in sel)
      + '            end\n'
      + bad('p_sel_d && p_sel && x_held !== live', 'x_held', 'live')
      + ''.join(bad(f'{n} !== g_{n}', n, f'g_{n}') for _, _, n in outs if n != 'p_rdata')
      + ''.join(bad(f'{n} !== gold.{n}', n, f'gold.{n}') for n, _ in own if n != 'rd_q')
      + bad('cleared && p_rdata !== g_p_rdata', 'p_rdata', 'g_p_rdata') + bad('cleared && rd_q !== gold.rd_q', 'rd_q', 'gold.rd_q')
      + ''.join(bad(f'x_{i}_{p} !== gold.{i}.{p}', f'x_{i}_{p}', f'gold.{i}.{p}') for i, p in strobes)
      + """        end
    end
    logic reported = 1'b0;
    task report;
        reported = 1'b1;
        $display("%m: %0d clocks compared with the reference; %0d accesses: %0d writes and %0d reads completed, %0d of them of a size the block drops, %0d after a wait",
                 n_cmp, n_acc, n_wr, n_rd, n_drop, n_wait);
        $display("%m: an access one clock after the last %0d; nem4 changed inside an access %0d, reset inside an access %0d; EUART not ready %0d clocks, SIM busy %0d; storage writes %0d",
                 n_b2b, n_nem4_mid, n_reset_mid, n_euart_full, n_sim_busy, n_storage_w);
        $display("%m: first clocks with a held decode not yet the access's: %0d of %0d writes, %0d of %0d reads; the SIM's held hit %0d, the EUART's %0d",
                 n_stale_w, n_first_w, n_stale_r, n_first_r, n_stale_sim, n_stale_eu);
        $display("%m: completed, writes/reads: """
      + ' '.join(f'{n} %0d/%0d' for n, _ in sel) + '",\n                 '
      + ', '.join(f'n_{n}_w, n_{n}_r' for n, _ in sel) + """);
    endtask
    final if (!reported) report();
endmodule
bind upp_periph periph_shadow #("""
      + ', '.join(f'.{p}({p})' for p in params) + ') shadow (.*,\n    .x_held({' + ', '.join(h for h, _ in held) + '}),\n    '
      + ', '.join(f'.x_{i}_{p}({i}.{p})' for i, p in strobes) + ',\n'
      + '    .x_sim_hit(simif.hit), .x_sim_hit_q(simif.hit_q), .x_eu_hit(euart1.hit), .x_eu_hit_q(euart1.hit_q),\n'
      + '    .x_eu_txw(euart1.tx_write), .x_eu_txw_q(euart1.tx_write_q), .x_eu_rxr(euart1.rx_read), .x_eu_rxr_q(euart1.rx_read_q));\n')
(b / 'periph_shadow.sv').write_text(sv)

if a.bench:
    # (the bench's own run flags but for the power-up contents: with the random ones of `make test`
    # the two instances start apart in registers no reset reaches, the DMA's address for one)
    cmd = ['make', '-C', str(root / 'sim'), a.bench, f'BUILD={b}', f'VBIND={b / "periph_shadow.sv"} ' + ' '.join(str(r) for r in refs),
           f'RUNFLAGS=+verilator+seed+{a.seed} +verilator+rand+reset+{a.init}']
    with (b / f'{a.bench}.log').open('w') as f:
        r = subprocess.run(cmd, stdout=f, stderr=subprocess.STDOUT)
    log = (b / f'{a.bench}.log').read_text().splitlines()
    print('\n'.join(l for l in log if '.shadow' in l or '%Fatal' in l or '%Error' in l or l.endswith('all checks passed') or l.endswith(' clocks')))
    raise SystemExit(r.returncode)

# ------------------------------------------------------------------ the block alone, a random driver on its bus
bus = ('clk', 'reset', 'nem4', 'p_sel', 'p_we', 'p_addr', 'p_wdata', 'p_be')
other = [(w, n) for _, w, n in ins if n not in bus]
rare = {'dma_err': 6, 'mdi_err': 6, 'bt_busy': 3, 'power_key': 5}       # up in one of 2^n draws
def draw(w, n):
    if n in rare: return f"{n} = (r() & {(1 << rare[n]) - 1}) == 0;"
    if n == 'adsp_tx_ready': return "adsp_tx_ready = tx_stall == 0 && (r() & 3) != 0;"
    if n == 'keys': return "keys = (r() & 7) == 0 ? $bits(keys)'(1) << (r() % $bits(keys)) : '0;"
    return f"{n} = $bits({n})'({{r(), r()}});"
tb = ('module periph_miter;\n    logic clk = 0, reset = 1, nem4 = 0, p_sel = 0, p_we = 0;\n    logic [27:0] p_addr = 0;\n'
      '    logic [31:0] p_wdata = 0;\n    logic [3:0] p_be = 0;\n'
      + ''.join(f'    logic {W(w)}{n} = 0;\n' for w, n in other) + ''.join(f'    wire {W(w)}{n};\n' for _, w, n in outs)
      + '    upp_periph #(.MMC_TIMEOUT_LOG2(8), .POWER_ON_HOLD_CLKS(3000), .ALARM_CLKS(5000)) dut (\n        '
      + ', '.join(f'.{n}({n})' for _, _, n in ports) + ');\n'
      + r'''
    longint CLOCKS, cycle = 0;
    logic violate = 0;
    logic [31:0] xs;
    function automatic [31:0] r();          // xorshift32
        xs ^= xs << 13; xs ^= xs >> 17; xs ^= xs << 5; return xs;
    endfunction
    function automatic integer rnd(input integer n); return integer'(r() % n); endfunction
    integer gap = 3, age = 0, tx_stall = 0, burst = 0;
    longint n_hang = 0, n_reset = 0, n_changed = 0;

    // an address of every range the block decodes, and of the ranges it does not
    function automatic [27:0] address();
        logic [27:0] x;
        case (rnd(100)) inside
            [0:17]:  case (rnd(5)) 0: x = 28'hC150800; 1: x = 28'hC150804; 2: x = 28'hC150808; 3: x = 28'hC15080C; default: x = 28'hC1500B8; endcase
            [18:33]: case (rnd(7)) 0: x = 28'hC150510; 1: x = 28'hC150514; 2: x = 28'hC150554; 3: x = 28'hC150558;
                                   4: x = 28'hC15055C; 5: x = 28'hC150560; default: x = 28'hC1500B8; endcase
            [34:41]: x = rnd(4) == 0 ? 28'hC120040 + 4 * rnd(16) : 28'hC120100 + 4 * rnd(96);      // interrupts (0x10C: the alarm's clear)
            [42:47]: x = 28'hC120300 + 4 * rnd(128);                                               // DMA
            [48:53]: x = 28'hC120600 + 4 * rnd(16);                                                // MMC
            [54:58]: x = 28'hC120A00 + 4 * rnd(48);                                                // timers
            [59:63]: x = 28'hC121200 + 4 * rnd(4);                                                 // LCD
            [64:66]: x = rnd(2) == 0 ? 28'hC120004 : 28'hC120020;                                  // clock control and status
            [67:72]: case (rnd(6)) 0: x = 28'hC150100; 1: x = 28'hC150014; 2: x = 28'hC150110; 3: x = 28'hC150114;
                                   4: x = rnd(2) == 0 ? 28'hC150010 : 28'hC150118; default: x = 28'hC150400 + 4 * rnd(8); endcase
            [73:76]: x = 28'hC150200 + 4 * rnd(4);                                                 // GENIO
            [77:80]: x = 28'hC150420 + 4 * rnd(2);                                                 // CBUS
            [81:83]: x = 28'hC1F0100 + 4 * rnd(4);                                                 // the date
            [84:87]: case (rnd(3)) 0: x = 28'hC14B004; 1: x = 28'hC1003E8; default: x = 28'hC1003EC; endcase
            [88:90]: x = 28'hDE00000 + 28'(r() & 32'h1FFFFC);                                      // STI
            [91:96]: case (rnd(6)) 0: x = 28'hC148000; 1: x = 28'hC149000; 2: x = 28'hC14D000 + 4 * rnd(1024); 3: x = 28'hC14F000 + 4 * rnd(1024);
                                   4: x = 28'hC150000 + 4 * rnd(1024); default: x = 28'hC100000 + 28'(r() & 32'hFFFFC); endcase
            default: x = 28'(r());
        endcase
        if (rnd(8) == 0) x[1:0] = 2'(r());
        return x;
    endfunction
    task automatic payload;
        p_addr = address();
        p_we = r()[7];
        case (rnd(10)) 0: p_be = 4'b0001; 1: p_be = 4'b0010; 2: p_be = 4'b0100; 3: p_be = 4'b1000; 4, 5: p_be = 4'b0011;
                       6: p_be = 4'b1100; 7, 8: p_be = 4'b1111; default: p_be = 4'(r()); endcase
        p_wdata = rnd(3) == 0 ? 32'(rnd(256)) : r();
        if (burst > 0) begin                                 // the EUART's data word, one write after the other
            p_addr = 28'hC150554; p_we = 1'b1; p_be = 4'b0011; burst--;
        end
    endtask

    task automatic step;
        logic w;
        #1;
        w = p_wait;
        clk = 1; #1;
        reset = 0;
        if (p_sel) begin
            age++;
            if (!w) begin                                   // this edge completed the access
                p_sel = 0;
                gap = (burst > 0 || rnd(3) != 0) ? 1 : rnd(20) == 0 ? 2 + rnd(300) : 1 + rnd(5);
            end else if (violate && rnd(3) == 0) begin      // (not the protocol: for --violate)
                payload(); n_changed++;
            end else if (age > 40000) begin                 // a block that does not let go: start over
                n_hang++; reset = 1; p_sel = 0; gap = 1 + rnd(4);
            end
        end else begin
            gap--;
            if (gap <= 0) begin
                p_sel = 1; age = 0;
                if (burst == 0 && nem4 && rnd(400) == 0) begin burst = 24; tx_stall = 300; end
                payload();
            end
        end
        if (rnd(150000) == 0 || (p_sel && rnd(30000) == 0)) begin     // a reset, with the bus's or without
            reset = 1; n_reset++;
            if (r()[3]) begin p_sel = 0; gap = 1 + rnd(4); end
        end
        if (rnd(3000) == 0) nem4 = !nem4;
        if (tx_stall > 0) tx_stall--;
'''
      + ''.join(f'        if ((r() & 7) == 0) {draw(w, n)}\n' for w, n in other)
      + r'''        #1; clk = 0;
        cycle++;
    endtask

    initial begin
        if (!$value$plusargs("clocks=%d", CLOCKS)) CLOCKS = 3000000;
        if (!$value$plusargs("seed=%d", xs)) xs = 1;
        xs = xs * 32'h9E3779B1 + 32'h7F4A7C15;
        if (xs == 0) xs = 1;
        violate = $test$plusargs("violate");
        repeat (3) begin clk = 0; #1; clk = 1; #1; end
        clk = 0; reset = 1;
        step();
        while (cycle < CLOCKS) step();
        $display("%0d clocks; resets %0d, accesses given up after 40000 clocks %0d, payloads changed inside an access %0d", cycle, n_reset, n_hang, n_changed);
        dut.shadow.report();
        if (CLOCKS < 3000000) $display("(under 3,000,000 clocks: the coverage is not required)");
        else if (!(dut.shadow.n_wr > 100000 && dut.shadow.n_rd > 100000 && dut.shadow.n_wait > 300 && dut.shadow.n_b2b > 100000 &&
              dut.shadow.n_stale_w > 50000 && dut.shadow.n_stale_r > 50000 && dut.shadow.n_stale_sim > 10000 && dut.shadow.n_stale_eu > 10000 &&
              dut.shadow.n_nem4_mid > 100 && dut.shadow.n_reset_mid > 10 && dut.shadow.n_storage_w > 5000 && dut.shadow.n_euart_full > 100 &&
              dut.shadow.n_sim_busy > 100 &&
''' + ' &&\n'.join(f'              dut.shadow.n_{n}_w > 300 && dut.shadow.n_{n}_r > 300' for n, _ in sel) + r''')) begin
            $display("the run did not cover what it has to"); $fatal(1, "COVERAGE");
        end
        $display("PASS: upp_periph equals its reference in every clock");
        $finish;
    end
endmodule
''')
(b / 'tb.sv').write_text(tb)
rtl = root / 'rtl'
args = [sim, 'verilator', '-DNGAGE_DEBUG=1', '--binary', '--timing', '--assert', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-O3',
        '--x-assign', 'unique', '--x-initial', 'unique', '--top-module', 'periph_miter', '-j', '6', '--Mdir', str(b / 'obj'),
        '-y', str(rtl / 'upp'), '-y', str(rtl / 'mem'), '-y', str(rtl / 'board'), '+libext+.sv+.v',
        str(rtl / 'board/ngage_keys.sv'), str(b / 'tb.sv'), a.dut or str(rtl / 'upp/upp_periph.sv'),
        a.dut_simif or str(rtl / 'upp/upp_simif.v'), a.dut_euart or str(rtl / 'upp/upp_euart.v'),
        str(b / 'periph_shadow.sv')] + [str(r) for r in refs]
with (b / 'build.log').open('w') as f:
    r = subprocess.run(args, stdout=f, stderr=subprocess.STDOUT)
if r.returncode:
    print((b / 'build.log').read_text()[-4000:]); raise SystemExit('build failed')
run = [sim, str(b / 'obj/Vperiph_miter'), f'+clocks={a.clocks}', f'+seed={a.seed}', f'+verilator+seed+{a.seed}', f'+verilator+rand+reset+{a.init}']
if a.violate: run += ['+violate'] + ([] if a.protocol else ['+periph_no_protocol'])
with (b / 'run.log').open('w') as f:
    r = subprocess.run(run, stdout=f, stderr=subprocess.STDOUT)
print((b / 'run.log').read_text()[-3000:])
raise SystemExit(r.returncode)
