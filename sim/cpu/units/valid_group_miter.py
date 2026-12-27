#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The cache unit with its valid flags by groups of VALID_GROUP sets, against the unit before (631b6a0).

Until 631b6a0 arm925t_cache_tag_ram kept a live flag and a word of the valid
RAM for every four sets of a way. The group's size is a parameter now, and
the D-cache's is sixteen. The unit must do in every clock what the one
before did: every output and the registered metadata (valid, dirty, LRU, the
state) are compared, the reference read from git, under random requests over
every set of the 32 KB cache, tags from a small pool (so that lookups hit),
byte writes, accepted hits, holds, cache enable, whole-cache cleans and
invalidates, and line operations by address and by index.

Pairs: the D-cache's configuration (32 KB, dirty bits, the collision
register, the accepted-hit LRU update, the reported 8 KB index) with groups
of sixteen, eight and four; and the I-cache's (read-only) with sixteen and
four.

Since 2026-12-07 the unit is a cache of one size: the setting that made the
32 KB cache behave as the phone's smaller one (SMALL_SIZE, i_small) is gone
from it. The reference still has it and is built here without a smaller
cache (SMALL_SIZE = CACHE_SIZE, i_small low), so this comparison also holds
the unit without the setting to the one with it, at 32 KB.

What the grouping could break is counted and must occur: an install into a
dead group (which rewrites the group's other lanes), a lookup whose tag
matches a line that is not valid (a stale lane would answer), a write beside
a read of another set of the same group, and one of the same set.

Installs come at most every fourth clock: the FSMs' one-entry deferred-LRU
contract.
"""
from pathlib import Path
import re, subprocess, sys
GOLD = '631b6a0'
root = Path(__file__).resolve().parents[3]
sim = root / 'sim/verilator.sh'
b = root / 'sim/cpu/build/docker/valid-group-miter'; b.mkdir(parents=True, exist_ok=True)
gold = subprocess.check_output(['git', 'show', GOLD + ':rtl/cpu/arm925t_cache_tag_ram.sv'], cwd=root, text=True)
gold = gold.replace('arm925t_cache_tag_ram', 'gold_cache_tag_ram').replace('arm925t_cache_metadata_lanes', 'gold_cache_metadata_lanes')
# The single enum entry is now written directly in the cache.
gold = gold.replace('`ARM925T_DEFAULT_XX', "XX = 'X")
# Keep the reference RAM's joint read/write enable. The live RAM
# now accepts independent write strobes.
ram = subprocess.check_output(['git', 'show', GOLD + ':rtl/cpu/arm925t_ram.sv'], cwd=root, text=True)
(b / 'gold.sv').write_text((gold + '\n' + ram).replace('arm925t_ram', 'gold_ram'))

def port_list(src):
    ports = re.search(r'\)\s*\((.*?)\n\);', src, re.S)[1]
    ports = re.sub(r'\(\*.*?\*\)', '', ports, flags=re.S); ports = re.sub(r'/\*.*?\*/', '', ports, flags=re.S); ports = re.sub(r'//[^\n]*', '', ports)
    groups = re.findall(r'\b(input|output)\s+logic\s*((?:\[[^\]]+\]\s*)*)([\w,\s]+?)(?=,?\s*\b(?:input|output)\b|$)', ports, re.S)
    return [(direction, re.sub(r'\s+', '', width), re.sub(r'\s+', '', names))
            for direction, width, names in groups]

now = (root / 'rtl/cpu/arm925t_cache_tag_ram.sv').read_text()
assert [p for p in port_list(gold) if 'i_small' not in p[2]] == port_list(now), 'the ports changed'
ins, outs, decl = [], [], ''
for direction, width, names in port_list(now):
    for name in re.findall(r'\b[io]_\w+', names):
        if direction == 'input':
            ins.append(name); decl += f'logic {width} {name};\n'
        else:
            outs.append(name); decl += f'wire {width} ref_{name};\nwire {width} dut_{name};\n'
assert 'i_small' not in ins and len(ins) == 27 and len(outs) >= 20, (len(ins), len(outs))
def con(pre):
    # Drive the old unit with every random request, even during a hold.
    # At the new I-cache boundary a held request has no write strobe.
    values = {n: n for n in ins}
    if pre == 'dut':
        values['i_cache_tag_wr_en'] = 'i_cache_tag_wr_en && (CFG==0 || !i_hold)'
        values['i_cache_line_ben'] = "(CFG==0 || !i_hold) ? i_cache_line_ben : '0"
    return ',\n'.join([f'.{n}({v})' for n, v in values.items()] + [f'.{n}({pre}_{n})' for n in outs])
checks = '\n'.join(f'assert(dut_{n} === ref_{n}) else $fatal(1,"%m cycle %0d {n}",cycle);' for n in outs)
checks += '\n' + '\n'.join(f'assert(dut.{n} === gold.{n}) else $fatal(1,"%m cycle %0d {n}",cycle);' for n in ['valid_q', 'dirty_q', 'lru_q', 'state_ff'])
rand = '\n'.join(f'{n} = $random(rng);' for n in ins if n not in ['i_clk', 'i_reset'])
CYCLES = int(sys.argv[1]) if len(sys.argv) > 1 else 600000

tb = '''`include "arm925t_defines.svh"
// CFG 0: the D-cache's unit; CFG 1: the I-cache's. VG: the valid group.
module test #(parameter CFG=0, parameter VG=16)(output logic done);
localparam WAYS=2;
localparam CACHE_LINE=16;
localparam CACHE_SIZE=`ARM925T_CACHE_BYTES;
localparam SET_W=$clog2(CACHE_SIZE/WAYS/CACHE_LINE);
localparam VG_W=$clog2(VG);
''' + decl + f'''
gold_cache_tag_ram #(.WAYS(WAYS),.CACHE_SIZE(CACHE_SIZE),.SMALL_SIZE(CACHE_SIZE),.CACHE_LINE(CACHE_LINE),
    .TRACK_DIRTY(CFG==0),.REG_COLLISION(CFG==0),.ACCEPTED_HIT_UPDATE(CFG==0),
    .INDEX_SIZE(CFG==0 ? 32'd8192 : CACHE_SIZE)) gold (.i_small(1'b0),
{con('ref')});
arm925t_cache_tag_ram #(.WAYS(WAYS),.CACHE_LINE(CACHE_LINE),
    .TRACK_DIRTY(CFG==0),.REG_COLLISION(1'b1),.ACCEPTED_HIT_UPDATE(CFG==0),
    .VALID_GROUP(VG)) dut (
{con('dut')});
integer rng=32'h0d0e+CFG*16+VG,cycle;
integer hits=0,held=0,cleans=0,clears=0,lines=0,hum=0,collisions=0,high=0,revived=0,stale=0,beside=0,disabled=0;
integer line_ops=0,line_va=0,line_idx=0,resets=0,fresh=0;
logic [31:0] recent,line_at; logic [1:0] line_op_w; logic line_va_w,line_way_w;   // a line operation's window
// a clean's or a line operation's write while the pending address is in a group not written since reset
wire fresh_now;
if(CFG==0)begin:g_d
 assign fresh_now=(dut.tag_ram_clean||dut.line_clear)&&!gold.g_metadata[0].g_dirty.dirty_initialized[dut.pend_addr[SET_W-1:4]];
end else begin:g_i
 assign fresh_now=1'b0;
end
// An address: any line of the 32 KB cache and four values of the bits above its index.
function automatic [31:0] adr; input integer r; adr = 32'(r & 16'hFFFF); endfunction
task tick;
 i_clk=0; #5;
 // before the edge: what this clock writes and reads
 if(dut.valid_write_en&&dut.valid_write_data&&dut.valid_write_way[0]&&
    !dut.g_metadata[0].valid_live[dut.valid_write_set[SET_W-1:VG_W]])revived++;
 if((!i_hold||dut.tag_ram_clear||dut.line_clear)&&dut.valid_write_en&&
    dut.valid_write_set[SET_W-1:VG_W]==dut.rd_set[SET_W-1:VG_W]&&dut.valid_write_set!=dut.rd_set)beside++;
 if(!i_hold&&dut.tag_ram_wr_en&&dut.rd_set==dut.tag_ram_wr_addr)collisions++;
 if(fresh_now)fresh++;
 i_clk=1; #5;
 {checks}
 if(dut_o_cache_hit)hits++;
 if(i_hold)held++;
 if(dut.tag_ram_clean)cleans++;
 if(dut.tag_ram_clear)clears++;
 if(dut.line_clear)begin lines++; if(i_line_va)line_va++; else line_idx++; end
 if(dut.state_ff==dut.LINE_CHECK)line_ops++;
 if(i_reset)resets++;
 if(!i_cache_en)disabled++;
 if(i_accepted_hit&&i_hold)hum++;
 if(dut_o_cache_hit&&i_lookup_address[13:12]!=0)high++;
 for(int w=0;w<WAYS;w++)if(!dut.valid_q[w]&&dut.tag_va[w]==dut.lk_tag)stale++;
endtask
initial begin
 done=0; i_clk=0; i_reset=1;
 {rand}
 i_hold=0; tick(); i_reset=0;
 for(cycle=0;cycle<{CYCLES};cycle++) begin
  {rand}
  i_cache_line={{$random(rng),$random(rng),$random(rng),$random(rng)}};
  i_hold=($random(rng)&3)==0;
  i_address=adr($random(rng));
  i_address_nxt=cycle%3==0 ? i_address : adr($random(rng));
  i_lookup_address=cycle%7==0 ? adr($random(rng)) : i_address;
  i_accepted_address=cycle%2==0?i_address:i_address_nxt;
  // the tag written: the address's own bits above the index, any physical line
  i_cache_tag[`ARM925T_CACHE_TAG__TAG]=i_address[`ARM925T_VA__CACHE_TAG];
  i_cache_en=cycle%5000!=4999;
  // a reset every 50,000 clocks, and a clean and line operations while few
  // groups have been written since
  i_reset=cycle>40000 && cycle%50000==0;
  i_cache_clean_req=(cycle%5000>=3000 && cycle%5000<4000) || (cycle>40000 && cycle%50000>=400 && cycle%50000<700);
  i_cache_inv_req=cycle%5000>=4000 && cycle%5000<4010 && (cycle/5000)%4==3;
  // a line operation every 250 clocks outside the cleans: by address or by
  // index, any of the four operations, mostly at a line installed lately
  if(cycle%250==199)begin
   line_at=($random(rng)&3)==0 ? adr($random(rng)) : recent;
   line_op_w=2'($random(rng)); line_va_w=1'($random(rng)); line_way_w=1'($random(rng));
  end
  i_line_req=cycle%250>=200 && cycle%250<245 && !(cycle%5000>=2990 && cycle%5000<4020) && !(cycle%50000>=390 && cycle%50000<720);
  i_line_addr=line_at; i_line_op=line_op_w; i_line_va=line_va_w; i_line_way=line_way_w;
  i_wb_ack=($random(rng)&3)!=0;
  i_cache_tag_wr_en=i_cache_tag_wr_en&&(cycle%4==0);
  i_accepted_hit=i_accepted_hit&&(cycle%4==0);
  i_access=i_access&&(cycle%4==0);
  if(i_cache_tag_wr_en&&!i_idle&&!i_hold&&($random(rng)&7)==0)recent=i_address;
  if(cycle<32768) begin
   // every line of the 32 KB cache, with every single-byte mask, collision and hold
   i_idle=0; i_cache_tag_wr_en=1; i_accepted_hit=0; i_access=0; i_cache_way=1'(cycle>>10);
   i_address=32'((cycle&1023)<<4) | 32'((cycle>>11)<<14); i_address_nxt=i_address;
   i_cache_tag[`ARM925T_CACHE_TAG__TAG]=i_address[`ARM925T_VA__CACHE_TAG];
   i_cache_line_ben=16'(1<<((cycle>>11)&15));
   i_cache_en=1; i_cache_clean_req=0; i_cache_inv_req=0; i_line_req=0;
  end
  tick();
 end
 // a whole dirty walk to its end, a line operation by index, an invalidate
 i_reset=1; tick(); i_reset=0;
 i_cache_tag_wr_en=1; i_cache_line_ben='1; i_cache_tag_dirty=1;
 i_cache_en=1; i_idle=0; i_access=0;
 i_cache_clean_req=0; i_cache_inv_req=0; i_line_req=0; i_hold=0;
 for(int n=0;n<2048;n++)begin i_address=32'(n<<4); i_cache_way=1'(n>>10); i_cache_tag[`ARM925T_CACHE_TAG__TAG]=i_address[`ARM925T_VA__CACHE_TAG]; tick(); tick(); tick(); tick(); end
 i_cache_tag_wr_en=0; i_cache_line_ben=0;
 i_accepted_hit=0; i_hold=0; i_wb_ack=1; i_line_req=0;
 i_cache_inv_req=0; i_cache_clean_req=1;
 repeat(80000)tick();
 i_cache_clean_req=0; repeat(4000)tick();
 i_line_req=1; i_line_op=3; i_line_va=0; i_line_way=i_cache_way; i_line_addr=32'h3120;
 repeat(64)tick(); i_line_req=0; repeat(8)tick();
 i_cache_inv_req=1; repeat(16)tick();
 $display("%m: hit %0d hold %0d clean %0d clear %0d HUM %0d collision %0d high %0d revived %0d tag-match-not-valid %0d beside %0d disabled %0d; line operations %0d, lines invalidated by address %0d, by index %0d",
          hits,held,cleans,clears,hum,collisions,high,revived,stale,beside,disabled,line_ops,line_va,line_idx);
 $display("%m: resets %0d, cleans and line clears beside a group not written since reset %0d",resets,fresh);
 assert(hits>1000&&held>100&&cleans>(CFG==0?10:-1)&&clears>0&&hum>100&&collisions>100&&high>500
        &&revived>500&&stale>1000&&beside>100&&disabled>10&&line_ops>1000&&line_va>100&&line_idx>100
        &&resets>5&&fresh>(CFG==0?20:-1)) else $fatal(1,"coverage");
 done=1;
end
endmodule
module group_miter;
wire [4:0] done;
test #(.CFG(0),.VG(16)) d_32k_16(done[0]);
test #(.CFG(0),.VG(8))  d_32k_8(done[1]);
test #(.CFG(0),.VG(4))  d_32k_4(done[2]);
test #(.CFG(1),.VG(4))  i_32k_4(done[3]);
test #(.CFG(1),.VG(16)) i_32k_16(done[4]);
initial begin wait(&done); $display("PASS: valid flags by groups of sixteen, eight and four sets against the unit of ''' + GOLD + ''': every output and the registered metadata, at 32 KB, the unit without the smaller cache's setting against the one with it"); $finish; end
endmodule
'''
(b / 'tb.sv').write_text(tb)
args = [sim, 'verilator', '--binary', '--timing', '--assert', '-Wno-fatal', '--top-module', 'group_miter', '-j', '6', '--Mdir', str(b / 'obj'),
        '-I' + str(root / 'rtl/cpu'), str(b / 'tb.sv'), str(b / 'gold.sv'), str(root / 'rtl/cpu/arm925t_cache_tag_ram.sv'),
        str(root / 'rtl/cpu/arm925t_ram.sv'), str(root / 'sim/stubs/altsyncram.sv')]   # the RAMs are Altera's megafunction; the bench's model of it
with (b / 'build.log').open('w') as f: subprocess.run(args, stdout=f, stderr=subprocess.STDOUT, check=True)
with (b / 'run.log').open('w') as f: run = subprocess.run([sim, str(b / 'obj/Vgroup_miter')], stdout=f, stderr=subprocess.STDOUT)
print((b / 'run.log').read_text())
sys.exit(run.returncode)
