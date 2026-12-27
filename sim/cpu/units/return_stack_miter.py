#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The predictor with its return stack written a clock later, against the previous stack (631b6a0).

arm925t_predict registers a return-stack write whole and lets the stack take
it in the next clock (STACK_STAGED); every read goes through the stack with
that write in. It must give the same answers in every clock as the predictor
that wrote the stack in the clock of the decision. Both use the current
branch table. The stack declarations and the entire target, depth and
repair logic for the reference come from git. Compare every output. The
inputs train entries of every kind on a small pool of addresses, look them
up, accept or hold the predictions, and repair (restore, call, return,
clear) at random.

Counted, and required: calls pushed, returns popped, repairs of each kind,
reads of the stack in the clock after a write (a return or a repair
straight after a call), where only the staged write holds the value, and
calls accepted in the clock of a predictor clear (which push nothing).
"""
from pathlib import Path
import subprocess, sys
GOLD = '631b6a0'
root = Path(__file__).resolve().parents[3]
sim = root / 'sim/verilator.sh'
out = root / 'sim/cpu/build/docker/return-stack-miter'
out.mkdir(parents=True, exist_ok=True)
gold = subprocess.check_output(['git', 'show', GOLD + ':rtl/cpu/arm925t_predict.sv'], cwd=root, text=True)
now = (root / 'rtl/cpu/arm925t_predict.sv').read_text()
# Isolate the stack comparison from unrelated changes to BTB training,
# indexing and invalidation. Share only the interface and table logic.
stack = '(* dont_retime *) logic [2:0] pointer;'
table = 'logic [1:0] update_state;'
target = 'assign o_target ='
gold = (now[:now.index(stack)] + gold[gold.index(stack):gold.index(table)] +
        now[now.index(table):now.index(target)] + gold[gold.index(target):])
(out / 'gold.sv').write_text(gold.replace('module arm925t_predict', 'module gold_predict'))
CYCLES = int(sys.argv[1]) if len(sys.argv) > 1 else 3000000
tb = '''module miter(output logic done);
    logic clk=0,reset,clear,lookup,thumb,accept,update,repair,sel_redirect,sel_predicted;
    logic [31:0] pc,pc_redirect,pc_sequential,link,u_pc,u_target;
    logic [2:0] repair_pointer; logic [3:0] repair_count; logic [1:0] repair_action,u_state,u_kind;
    logic u_thumb,u_taken,u_hit;
    wire hit[2],taken[2]; wire [31:0] target[2]; wire [1:0] state[2],kind[2]; wire [2:0] pointer[2]; wire [3:0] count[2];
`define PORTS(g) (.i_clk(clk),.i_reset(reset),.i_clear(clear),.i_lookup(lookup),.i_pc(pc), \\
            .i_pc_redirect(pc_redirect),.i_pc_sequential(pc_sequential),.i_sel_redirect(sel_redirect), \\
            .i_sel_predicted(sel_predicted),.i_thumb(thumb),.i_accept(accept),.i_update(update), \\
            .i_update_pc(u_pc),.i_update_target(u_target),.i_update_thumb(u_thumb), \\
            .i_update_taken(u_taken),.i_update_hit(u_hit),.i_update_state(u_state),.i_update_kind(u_kind), \\
            .i_repair(repair),.i_repair_pointer(repair_pointer),.i_repair_count(repair_count), \\
            .i_repair_action(repair_action),.i_repair_link(link), \\
            .o_hit(hit[g]),.o_taken(taken[g]),.o_target(target[g]),.o_state(state[g]),.o_kind(kind[g]), \\
            .o_pointer(pointer[g]),.o_count(count[g]))
    gold_predict gold `PORTS(0);
    arm925t_predict dut `PORTS(1);
    integer rng=32'h0a57,cycle,pushes=0,pops=0,rep_call=0,rep_ret=0,rep_restore=0,rep_clear=0,after=0,ret_hits=0,deep=0,clear_call=0;
    // xorshift32: $random's low bits repeat from call to call, and the conditions here are made of them
    logic [31:0] xs=32'h2545f491;
    function automatic [31:0] r(); xs^=xs<<13; xs^=xs>>17; xs^=xs<<5; return xs; endfunction
    // few addresses, so that lookups meet trained entries of every kind
    function automatic [31:0] addr(); return {24'd0,8'(r()&8'h7e)}|((r()&7)==0?32'h4000:32'd0); endfunction
    initial begin
        done=0;reset=1;
        for(cycle=0;cycle<''' + str(CYCLES) + ''';cycle++)begin
            if(cycle>3)reset=(r()%200000)==0;
            clear=(r()%500)==0;lookup=(r()&7)!=0;thumb=(r()&15)==0;
            accept=(r()&3)!=0;update=(r()&3)==0;repair=(r()&15)==0;
            sel_redirect=(r()&7)==0;sel_predicted=taken[0]&&(r()&1)!=0;
            pc_redirect=addr();pc_sequential=addr();
            pc=sel_redirect?pc_redirect:sel_predicted?target[0]:pc_sequential;
            link=r();repair_pointer=3'(r());repair_count=4'(r()%9);repair_action=2'(r());
            // a repair is most often the stack as it stands (a mispredicted branch's own record)
            if((r()&3)!=0)begin repair_pointer=pointer[0];repair_count=count[0];end
            u_pc=addr();u_target=addr();u_thumb=thumb;u_taken=(r()&3)!=0;u_hit=r()&1;
            u_state=2'(r());u_kind=2'(r()%3);
            #1;
            // before the edge: what this clock does to the stack, and whether it reads the entry the last clock wrote
            if(!reset&&!repair&&clear&&accept&&taken[0]&&kind[0]==1)clear_call++;
            if(!reset&&repair)begin
                case(repair_action) 0:rep_restore++; 1:rep_call++; 2:rep_ret++; default:rep_clear++; endcase
                if(dut.push_r_v||dut.push_a_v)after++;
            end else if(!reset&&!clear&&accept&&taken[0])begin
                if(kind[0]==1)pushes++;
                if(kind[0]==2&&count[0]!=0)begin pops++; if(dut.push_r_v||dut.push_a_v)after++; end
            end
            clk=1;#1;clk=0;#1;
            if({hit[0],taken[0],target[0],state[0],kind[0],pointer[0],count[0]}!==
               {hit[1],taken[1],target[1],state[1],kind[1],pointer[1],count[1]})
                $fatal(1,"cycle %0d: the predictors differ",cycle);
            if(hit[0]&&kind[0]==2&&count[0]!=0)ret_hits++;
            if(count[0]>=4)deep++;
        end
        $display("calls pushed %0d, returns popped %0d, repairs: restore %0d call %0d return %0d clear %0d; stack read the clock after a write %0d; return predictions %0d; clocks four deep or more %0d; a call accepted in a clear's clock %0d",
                 pushes,pops,rep_restore,rep_call,rep_ret,rep_clear,after,ret_hits,deep,clear_call);
        if(!(pushes>10000&&pops>10000&&rep_restore>10000&&rep_call>10000&&rep_ret>10000&&rep_clear>10000&&after>5000&&ret_hits>10000&&deep>10000&&clear_call>100))$fatal(1,"coverage");
        $display("PASS: the return stack written a clock later, against the return stack of ''' + GOLD + ''': every output in every clock");
        done=1;$finish;
    end
endmodule
'''
(out / 'tb.sv').write_text(tb)
dut = sys.argv[2] if len(sys.argv) > 2 else str(root / 'rtl/cpu/arm925t_predict.sv')   # (a faulty copy, to try the miter)
obj = out / ('obj' if len(sys.argv) <= 2 else 'obj-' + Path(dut).stem)   # a build of its own for each unit tried
args = [sim, 'verilator', '--binary', '--timing', '-Wno-fatal', '--top-module', 'miter', '-j', '4', '--Mdir', str(obj),
        str(out / 'tb.sv'), str(out / 'gold.sv'), dut, str(root / 'rtl/cpu/arm925t_ram_nopipe.sv')]
with (out / 'build.log').open('w') as f:
    subprocess.run(args, stdout=f, stderr=subprocess.STDOUT, check=True)
run = subprocess.run([sim, str(obj / 'Vmiter')], capture_output=True, text=True)
(out / 'run.log').write_text(run.stdout + run.stderr)
print('\n'.join(l for l in (run.stdout + run.stderr).splitlines() if l and not l.startswith('- ')))
sys.exit(run.returncode)
