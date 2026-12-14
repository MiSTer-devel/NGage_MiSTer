#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The predictor's training fields load without A's finish (BTB_FREE): the same CPU in every clock.

Until 631b6a0 arm925t_execute loaded o_btb_pc, _thumb, _taken, _hit, _target,
_state and _kind under A's finish, with o_btb_update. They now load on every
clock with a record in A. Three checks, the first two against that commit's
source read from git:

1. Text. The original change (dcf5c74) moved only those assignments.
   The current execute stage must still have the same seven assignments
   under a_valid and never read those fields. It may change other logic.
2. Proof (yosys). In the present stage, beside registers loaded under finish
   as before: after any one clock from any state, o_btb_update high means
   that the seven fields equal those registers.
3. The reader (Verilator). Two predictors on the same inputs, the second
   with its training fields scrambled in every clock without an update:
   every output is the same in every clock.
"""
from pathlib import Path
import re
import subprocess

GOLD = '631b6a0'
MOVED = 'dcf5c74'
FIELDS = ('pc', 'thumb', 'taken', 'hit', 'target', 'state', 'kind')
root = Path(__file__).resolve().parents[3]
out = root / 'sim/cpu/build/btb-payload'
out.mkdir(parents=True, exist_ok=True)
gold = subprocess.check_output(['git', 'show', GOLD + ':rtl/cpu/arm925t_execute.sv'], cwd=root, text=True)
moved = subprocess.check_output(['git', 'show', MOVED + ':rtl/cpu/arm925t_execute.sv'], cwd=root, text=True)
now = (root / 'rtl/cpu/arm925t_execute.sv').read_text()

# ------------------------------------------------------------------ 1. text
def bare(text):
    return re.sub(r'\s+', '', re.sub(r'//[^\n]*', '', text))

load = re.compile(r'o_btb_(?:' + '|'.join(FIELDS) + r')<=(?!0;)[^;]+;')
gold_bare, now_bare = bare(gold), bare(now)
gold_loads, now_loads = load.findall(gold_bare), load.findall(now_bare)
assert len(gold_loads) == 7 and sorted(gold_loads) == sorted(now_loads), (gold_loads, now_loads)
moved_bare = bare(moved)
assert sorted(load.findall(moved_bare)) == sorted(gold_loads)
rest_gold, rest_moved = load.sub('', gold_bare), load.sub('', moved_bare)
assert rest_moved.count('if(a_valid)beginend') == 1
assert rest_gold == rest_moved.replace('if(a_valid)beginend', ''), 'the original change differs elsewhere'
training = 'if(a_valid)begin' + ''.join(load.findall(moved_bare)) + 'end'
assert training in moved_bare and training in now_bare
body = now_bare[now_bare.index(');') + 2:]
reads = re.findall(r'o_btb_(?:' + '|'.join(FIELDS) + r')(?!<=)', body)
assert not reads, reads
# under which condition the old source loaded them
at = gold.index('if(finish)begin')
assert all(gold.index('o_btb_%s<=' % f, at) < gold.index('if(accept)begin', at) for f in FIELDS)

# ----------------------------------------------------------------- 2. proof
shadow = '    // proof only: the seven fields as they were loaded until ' + GOLD + '\n'
shadow += '    logic [31:0] was_pc,was_target;logic was_thumb,was_taken,was_hit;logic [1:0] was_state,was_kind;\n'
shadow += '    always_ff @(posedge i_clk)\n        if(i_reset)begin ' + ''.join('was_%s<=0;' % f for f in FIELDS) + 'end\n'
shadow += '        else if(finish)begin\n'
for stmt in re.findall(r'o_btb_(?:' + '|'.join(FIELDS) + r')<=[^;]+;', gold[at:gold.index('if(accept)begin', at)]):
    shadow += '            ' + ' '.join(stmt.replace('o_btb_', 'was_', 1).split()) + '\n'
shadow += '        end\n'
shadow += '    wire btb_differs=o_btb_update&&{' + ','.join('o_btb_' + f for f in FIELDS) + '}!={' + \
          ','.join('was_' + f for f in FIELDS) + '};\n'
assert all(('was_%s<=' % f) in shadow.split('else if(finish)')[1] for f in FIELDS), shadow
end = now.rindex('endmodule')
(out / 'execute_proof.sv').write_text(now[:end] + shadow + now[end:])
srcs = [str(out / 'execute_proof.sv')] + [str(root / 'rtl/cpu' / f) for f in
        ('arm925t_forward.sv', 'arm925t_rotate.sv', 'arm925t_alu.sv')]
verilog = subprocess.check_output(['sv2v', '-I', str(root / 'rtl/cpu'), '--top=arm925t_execute'] + srcs, text=True)
end = verilog.index('endmodule', verilog.index('module arm925t_execute'))
(out / 'execute_proof.v').write_text(verilog[:end] + '\talways @* assert(!btb_differs);\n' + verilog[end:])
# From any state (no initial values), after one clock: the assertion holds.
# Yosys can infer a ROM for the logical ALU table. Lower it for SAT.
command = 'read_verilog -formal execute_proof.v; prep -top arm925t_execute; flatten; memory_map; chformal -lower; ' \
          'sat -seq 2 -prove-asserts -prove-skip 1 -verify'
with (out / 'proof.log').open('w') as log:
    subprocess.run(['yosys', '-p', command], cwd=out, stdout=log, stderr=subprocess.STDOUT, check=True)
assert 'SUCCESS!' in (out / 'proof.log').read_text()
# The proof can fail: with the reference loaded a clock late it must.
late = verilog[:end].replace('if (finish) begin\n\t\t\twas_pc', 'if (a_valid) begin\n\t\t\twas_pc', 1)
late = late.replace('was_taken <= condition_pass', 'was_taken <= !condition_pass', 1)
assert late != verilog[:end]
(out / 'execute_broken.v').write_text(late + '\talways @* assert(!btb_differs);\n' + verilog[end:])
broken = subprocess.run(['yosys', '-p', command.replace('execute_proof.v', 'execute_broken.v')], cwd=out,
                        capture_output=True, text=True)
assert broken.returncode != 0 and 'FAIL' in broken.stdout.upper(), 'the proof passes on a wrong reference'

# ---------------------------------------------------------------- 3. reader
tb = '''module pair(output logic done);
    logic clk=0,reset,clear,lookup,thumb,accept,update,repair,sel_redirect,sel_predicted;
    logic [31:0] pc,pc_redirect,pc_sequential,link;
    logic [2:0] repair_pointer; logic [3:0] repair_count; logic [1:0] repair_action;
    logic [31:0] u_pc[2],u_target[2]; logic u_thumb[2],u_taken[2],u_hit[2]; logic [1:0] u_state[2],u_kind[2];
    wire hit[2],taken[2]; wire [31:0] target[2]; wire [1:0] state[2],kind[2]; wire [2:0] pointer[2]; wire [3:0] count[2];
    for(genvar g=0;g<2;g++)begin:copy
        arm925t_predict u(.i_clk(clk),.i_reset(reset),.i_clear(clear),.i_lookup(lookup),.i_pc(pc),
            .i_pc_redirect(pc_redirect),.i_pc_sequential(pc_sequential),.i_sel_redirect(sel_redirect),
            .i_sel_predicted(sel_predicted),.i_thumb(thumb),.i_accept(accept),.i_update(update),
            .i_update_pc(u_pc[g]),.i_update_target(u_target[g]),.i_update_thumb(u_thumb[g]),
            .i_update_taken(u_taken[g]),.i_update_hit(u_hit[g]),.i_update_state(u_state[g]),.i_update_kind(u_kind[g]),
            .i_repair(repair),.i_repair_pointer(repair_pointer),.i_repair_count(repair_count),
            .i_repair_action(repair_action),.i_repair_link(link),
            .o_hit(hit[g]),.o_taken(taken[g]),.o_target(target[g]),.o_state(state[g]),.o_kind(kind[g]),
            .o_pointer(pointer[g]),.o_count(count[g]));
    end
    integer rng=32'h0b7b,cycle,updates=0,hits=0,takens=0,collisions=0,scrambled=0;
    // xorshift32: $random's low bits repeat from call to call, and the conditions here are made of them
    logic [31:0] xs=32'h2545f491;
    function automatic [31:0] r(); xs^=xs<<13; xs^=xs>>17; xs^=xs<<5; return xs; endfunction
    // few addresses, so that lookups meet trained entries and writes meet reads
    function automatic [31:0] addr(); return {22'd0,10'(r()&10'h3fe)}|((r()&7)==0?32'h4000:32'd0); endfunction
    initial begin
        done=0;reset=1;
        for(cycle=0;cycle<2000000;cycle++)begin
            if(cycle>3)reset=(r()%50000)==0;
            clear=(r()%20000)==0;lookup=(r()&3)!=0;thumb=(r()&7)==0;
            accept=r()&1;update=(r()&3)==0;repair=(r()&31)==0;
            sel_redirect=(r()&7)==0;sel_predicted=taken[0]&&(r()&1)!=0;   // a predicted launch needs a taken entry
            pc_redirect=addr();pc_sequential=addr();
            // the fetch's launch address is one of the three candidates
            pc=sel_redirect?pc_redirect:sel_predicted?target[0]:pc_sequential;
            link=r();repair_pointer=3'(r());repair_count=4'(r()%9);repair_action=2'(r());
            u_pc[0]=addr();u_target[0]=addr();u_thumb[0]=thumb;u_taken[0]=r()&1;u_hit[0]=r()&1;
            u_state[0]=2'(r());u_kind[0]=2'(r()%3);
            u_pc[1]=u_pc[0];u_target[1]=u_target[0];u_thumb[1]=u_thumb[0];u_taken[1]=u_taken[0];u_hit[1]=u_hit[0];
            u_state[1]=u_state[0];u_kind[1]=u_kind[0];
            if(!update)begin
                u_pc[1]=addr();u_target[1]=r();u_thumb[1]=r()&1;u_taken[1]=r()&1;
                u_hit[1]=r()&1;u_state[1]=2'(r());u_kind[1]=2'(r());scrambled++;
            end
            #1;
            if(update&&lookup&&!reset&&!clear&&u_pc[0][8:1]==pc[8:1])collisions++;
            clk=1;#1;clk=0;#1;
            if({hit[0],taken[0],target[0],state[0],kind[0],pointer[0],count[0]}!==
               {hit[1],taken[1],target[1],state[1],kind[1],pointer[1],count[1]})
                $fatal(1,"cycle %0d: the predictor read its training fields without an update",cycle);
            if(update)updates++;
            if(hit[0])hits++;
            if(taken[0])takens++;
        end
        $display("updates %0d hits %0d taken %0d write/read collisions %0d scrambled clocks %0d",updates,hits,takens,collisions,scrambled);
        if(!(updates>100000&&hits>10000&&takens>1000&&collisions>100&&scrambled>100000))$fatal(1,"coverage");
        done=1;$finish;
    end
endmodule
'''
(out / 'pair.sv').write_text(tb)
args = ['verilator', '--binary', '--timing', '-Wno-fatal', '--top-module', 'pair', '-j', '4', '--Mdir', str(out / 'obj'),
        str(out / 'pair.sv'), str(root / 'rtl/cpu/arm925t_predict.sv'), str(root / 'rtl/cpu/arm925t_ram_nopipe.sv')]
with (out / 'pair-build.log').open('w') as f:
    subprocess.run(args, stdout=f, stderr=subprocess.STDOUT, check=True)
run = subprocess.run([str(out / 'obj/Vpair')], capture_output=True, text=True)
(out / 'pair-run.log').write_text(run.stdout + run.stderr)
assert run.returncode == 0, run.stdout[-2000:]
print(next(l for l in run.stdout.splitlines() if l.startswith('updates')))
print('PASS: the training fields are the ones loaded under finish whenever o_btb_update is high (proved, against '
      + GOLD + '), and the predictor reads them under its update alone')
