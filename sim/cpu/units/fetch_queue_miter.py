#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The fetch stage with its queue written a clock later, against the fetch stage before (631b6a0).

arm925t_fetch registers a pushed packet whole and lets the queue's entry
take it in the next clock (QUEUE_STAGED); every read goes through the queue
with that write in. It must do in every clock what the stage did that wrote
the entry in the clock of the push: the two, the reference read from git,
run on the same inputs, and every output is compared, and the queue itself
(the new stage's view of each entry against the old stage's entry), the
tail, the head and the count.

The inputs are arbitrary: redirects, the cache's answers (data, acknowledge,
error, retry, a fill pending, done and faulted), decode's readiness in runs
that fill and drain the queue, and predictor updates.

Counted, and required: pushes, pops, pushes that land at the head, clocks
with the queue full, a fill finishing with a pending entry in the queue and
with a pending packet still in the stage, a redirect and a pop in the clock
after a push (which read the staged packet), and a push in a reset's clock.
"""
from pathlib import Path
import subprocess, sys
GOLD = '631b6a0'
root = Path(__file__).resolve().parents[3]
sim = root / 'sim/verilator.sh'
out = root / 'sim/cpu/build/docker/fetch-queue-miter'
out.mkdir(parents=True, exist_ok=True)
gold = subprocess.check_output(['git', 'show', GOLD + ':rtl/cpu/arm925t_fetch.sv'], cwd=root, text=True)
# Keep the 631b6a0 queue and all of its decisions. Both queues receive
# the same speculative RAM reads. Explicitly model the one invalid F1
# slot on a partial-tag alias. fetch_tb checks its recovery separately.
gold = gold.replace('    assign launch_pc =', """    wire probe;
    wire spec = probe && f1.valid && f1.epoch == epoch && !killed;
    wire bubble = spec && !predicted;
    assign launch_pc =""")
gold = gold.replace('.o_hit(prediction.hit)', '.o_probe_taken(probe), .o_hit(prediction.hit)')
gold = gold.replace(': predicted ? {prediction.target', ': spec ? {prediction.target')
gold = gold.replace(': predicted ? prediction.target', ': spec ? prediction.target')
gold = gold.replace("f1 <= {1'b1,launch_thumb", "f1 <= {!bubble,launch_thumb")
gold = gold.replace('sequential_pc <= predicted ?', 'sequential_pc <= bubble ? sequential_pc : predicted ?')
gold = gold.replace('sequential_thumb <= launch_thumb;', 'if (!bubble) sequential_thumb <= launch_thumb;')
(out / 'gold.sv').write_text(gold.replace('module arm925t_fetch', 'module gold_fetch'))
CYCLES = int(sys.argv[1]) if len(sys.argv) > 1 else 3000000
OUTS = ['o_address_nxt', 'o_address_check', 'o_address', 'o_request', 'o_stall', 'o_dbg_fetch', 'o_valid', 'o_pc', 'o_word',
        'o_thumb', 'o_fault', 'o_predicted', 'o_pred_hit', 'o_pred_target', 'o_pred_state', 'o_pred_kind', 'o_ras_pointer', 'o_ras_count']
WIDTH = {'o_address_nxt': 32, 'o_address_check': 32, 'o_address': 32, 'o_dbg_fetch': 2, 'o_pc': 32, 'o_word': 32, 'o_pred_target': 32,
         'o_pred_state': 2, 'o_pred_kind': 2, 'o_ras_pointer': 3, 'o_ras_count': 4}
decl = ''.join('    wire [%d:0] g_%s, d_%s;\n' % (WIDTH.get(o, 1) - 1, o, o) for o in OUTS)
ports = lambda p: ', '.join('.%s(%s_%s)' % (o, p, o) for o in OUTS)
cmp = ' || '.join('g_%s !== d_%s' % (o, o) for o in OUTS)
tb = '''module miter(output logic done);
    logic clk=0,reset,redirect,redirect_thumb,predictor_clear,update,u_thumb,u_taken,u_hit,ack,error,retry,fill_pending,fill_done,fill_fault,ready;
    logic [31:0] redirect_target,redirect_link,u_pc,u_target,data;
    logic [2:0] redirect_pointer; logic [3:0] redirect_count; logic [1:0] redirect_action,u_state,u_kind;
''' + decl + '''`define IN .i_clk(clk),.i_reset(reset),.i_redirect(redirect),.i_redirect_thumb(redirect_thumb),.i_redirect_target(redirect_target), \\
        .i_redirect_pointer(redirect_pointer),.i_redirect_count(redirect_count),.i_redirect_action(redirect_action), \\
        .i_redirect_link(redirect_link),.i_predictor_clear(predictor_clear),.i_update(update),.i_update_pc(u_pc), \\
        .i_update_target(u_target),.i_update_thumb(u_thumb),.i_update_taken(u_taken),.i_update_hit(u_hit), \\
        .i_update_state(u_state),.i_update_kind(u_kind),.i_data(data),.i_ack(ack),.i_error(error),.i_retry(retry), \\
        .i_fill_pending(fill_pending),.i_fill_done(fill_done),.i_fill_fault(fill_fault),.i_ready(ready)
    gold_fetch gold (`IN, ''' + ports('g') + ''');
    arm925t_fetch dut (`IN, .o_queued(), ''' + ports('d') + ''');
    integer rng=32'h0f37,cycle,pushes=0,pops=0,at_head=0,full=0,done_in_queue=0,done_in_stage=0,redirect_after=0,pop_after=0,redirects=0,retries=0,resets=0,reset_push=0;
    // xorshift32: $random's low bits repeat from call to call, and the conditions here are made of them
    logic [31:0] xs=32'h2545f491;
    function automatic [31:0] r(); xs^=xs<<13; xs^=xs>>17; xs^=xs<<5; return xs; endfunction
    function automatic [31:0] addr(); return {24'd0,8'(r()&8'hfe)}|((r()&7)==0?32'h4000:32'd0); endfunction
    logic slow;   // decode holds for a run of clocks, so that the queue fills
    initial begin
        done=0;reset=1;slow=0;
        for(cycle=0;cycle<''' + str(CYCLES) + ''';cycle++)begin
            if(cycle>3)reset=(r()%20000)==0;
            if((r()&63)==0)slow=r()&1;
            redirect=(r()&31)==0;redirect_thumb=(r()&3)==0;redirect_target=addr();redirect_link=r();
            redirect_pointer=3'(r());redirect_count=4'(r()%9);redirect_action=2'(r());
            predictor_clear=(r()%2000)==0;update=(r()&3)==0;u_pc=addr();u_target=addr();u_thumb=(r()&3)==0;
            u_taken=(r()&3)!=0;u_hit=r()&1;u_state=2'(r());u_kind=2'(r()%3);
            data=r();ack=(r()&7)!=0;error=(r()&31)==0;retry=(r()&31)==0;
            fill_pending=(r()&3)==0;fill_done=(r()&3)==0;fill_fault=(r()&7)==0;
            ready=slow?(r()&7)==0:(r()&3)!=0;
            #1;
            // before the edge: what this clock does
            if(reset)begin resets++; if(gold.push)reset_push++; end
            if(!reset)begin
                if(gold.push)pushes++;
                if(gold.pop)pops++;
                if(gold.push&&(gold.pop?gold.next_select[gold.tail]:gold.head_select[gold.tail])&&!redirect)at_head++;
                if(gold.count==8)full++;
                if(redirect)redirects++;
                if(gold.retry)retries++;
                if(fill_done)for(int q=0;q<8;q++)if(gold.queue[q].pending&&!(dut.push_v&&dut.push_tail==q[2:0])&&gold.count!=0)begin done_in_queue++;break;end
                if(fill_done&&dut.push_v&&dut.push_pkt.pending)done_in_stage++;
                if(redirect&&dut.push_v&&dut.push_tail==0)redirect_after++;
                if(gold.pop&&dut.push_v&&gold.next_select[dut.push_tail])pop_after++;
            end
            clk=1;#1;clk=0;#1;
            if(''' + cmp + ''')
                $fatal(1,"cycle %0d: the fetch stages' outputs differ",cycle);
            for(int q=0;q<8;q++)if((dut.push_v&&dut.push_tail==q[2:0]?dut.push_pkt:dut.queue[q])!==gold.queue[q])$fatal(1,"cycle %0d: queue entry %0d differs",cycle,q);
            if({dut.tail,dut.head_select,dut.count,dut.head_ff}!=={gold.tail,gold.head_select,gold.count,gold.head_ff})$fatal(1,"cycle %0d: the queue's pointers or head differ",cycle);
        end
        $display("pushes %0d, pops %0d, pushes at the head %0d, clocks full %0d, redirects %0d, retries %0d; a fill done with a pending entry in the queue %0d, in the stage %0d; in the clock after a push: a redirect reading entry 0 %0d, a pop reading the pushed entry %0d; resets %0d, with a push in the reset's clock %0d",
                 pushes,pops,at_head,full,redirects,retries,done_in_queue,done_in_stage,redirect_after,pop_after,resets,reset_push);
        if(!(pushes>100000&&pops>100000&&at_head>10000&&full>10000&&redirects>10000&&retries>1000&&done_in_queue>10000&&done_in_stage>10000&&redirect_after>1000&&pop_after>10000&&resets>50&&reset_push>10))$fatal(1,"coverage");
        $display("PASS: the fetch queue written a clock later, against the fetch stage of ''' + GOLD + ''': every output, the queue, its pointers and its head in every clock");
        done=1;$finish;
    end
endmodule
'''
(out / 'tb.sv').write_text(tb)
dut = sys.argv[2] if len(sys.argv) > 2 else str(root / 'rtl/cpu/arm925t_fetch.sv')   # (a faulty copy, to try the miter)
obj = out / ('obj' if len(sys.argv) <= 2 else 'obj-' + Path(dut).stem)   # a build of its own for each unit tried
args = [sim, 'verilator', '--binary', '--timing', '-Wno-fatal', '--top-module', 'miter', '-j', '4', '--Mdir', str(obj),
        str(out / 'tb.sv'), str(out / 'gold.sv'), dut, str(root / 'rtl/cpu/arm925t_predict.sv'), str(root / 'rtl/cpu/arm925t_ram_nopipe.sv')]
with (out / 'build.log').open('w') as f:
    subprocess.run(args, stdout=f, stderr=subprocess.STDOUT, check=True)
run = subprocess.run([sim, str(obj / 'Vmiter')], capture_output=True, text=True)
(out / 'run.log').write_text(run.stdout + run.stderr)
print('\n'.join(l for l in (run.stdout + run.stderr).splitlines() if l and not l.startswith('- ')))
sys.exit(run.returncode)
