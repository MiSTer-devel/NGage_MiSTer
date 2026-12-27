#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Cycle-exact cache RAM/metadata miter against the reviewed metadata-RAM source (9037af9).

Compares all outputs and registered metadata state under randomized per-cycle requests,
byte writes, accepted HUM hits, holds, cache enable, fills and maintenance.
Fill/HUM bursts respect the FSM's one-entry deferred-LRU contract.
The golden RTL (and the RAM modules it used) is read from git, not a
reimplementation of its behavior. It runs in the short-read configuration,
the only one the current tag RAM keeps; ports the golden had and the current
one removed (the prefetch lookup, the long-read stall and check addresses)
are driven at random on the golden only.
"""
from pathlib import Path
import re, subprocess
root=Path(__file__).resolve().parents[3]
sim = root / 'sim/verilator.sh'
b=root/'sim/cpu/build/docker/metadata-miter'; b.mkdir(parents=True,exist_ok=True)
git=lambda f:subprocess.check_output(['git','show','9037af9:'+f],cwd=root,text=True)
# The golden revision is from before the CPU's files were renamed: its paths,
# module names and header files are the old ones (zap_*).
s=git('rtl/cpu/zap/zap_cache_tag_ram.sv')
ren=lambda t:(t.replace('zap_cache_tag_ram','gold_cache_tag_ram').replace('zap_cache_metadata_ram','gold_cache_metadata_ram')
              .replace('zap_ram_simple_ben','gold_ram_simple_ben').replace('zap_ram_simple ','gold_ram_simple ').replace('module zap_ram_simple','module gold_ram_simple')
              .replace('endmodule : zap_ram_simple_ben','endmodule : gold_ram_simple_ben').replace('endmodule : zap_ram_simple','endmodule : gold_ram_simple'))
(b/'gold.sv').write_text(ren(s)+ren(git('rtl/cpu/zap/zap_ram_simple.sv'))+ren(git('rtl/cpu/port/zap_ram_simple_ben.sv')))
for h in ('zap_defines.svh','zap_localparams.svh','zap_functions.svh'):
 (b/h).write_text(git('rtl/cpu/zap/'+h))
# Extract the actual port declarations so every output is compared, including
# the registered AND next Wishbone ports during clean/line writeback.
def port_list(src):
 ports=re.search(r'\)\s*\((.*?)\n\);', src, re.S)[1]
 ports=re.sub(r'\(\*.*?\*\)','',ports,flags=re.S); ports=re.sub(r'/\*.*?\*/','',ports,flags=re.S); ports=re.sub(r'//[^\n]*','',ports)
 return re.findall(r'\b(input|output)\s+logic\s*((?:\[[^\]]+\]\s*)*)([\w,\s]+?)(?=,?\s*\b(?:input|output)\b|$)',ports,re.S)
cur=port_list((root/'rtl/cpu/arm925t_cache_tag_ram.sv').read_text())
cur_names={n for _,_,names in cur for n in re.findall(r'\b[io]_\w+',names)}
ins=[];outs=[];gold_ins=[];gold_outs=[];all_ins=[];decl=''
for direction,width,names in port_list(s):
 for name in re.findall(r'\b[io]_\w+',names):
  both=name in cur_names
  if direction=='input':(ins if both else gold_ins).append(name); all_ins.append(name)
  else:(outs if both else gold_outs).append(name)
  decl+=f'logic {width} {name};\n'
  if direction=='output':decl+=f'wire {width} gold_{name};\n'
assert len(ins)==27 and sorted(gold_ins)==['i_lookup_check_address','i_lookup_stall','i_pf_addr'],(len(ins),gold_ins)
assert gold_outs==['o_pf_hit'],gold_outs
con=lambda golden:',\n'.join([f'.{n}({"gold_" if golden and n in outs+gold_outs else ""}{n})' for n in ins+outs]+
                                ([f'.{n}({n})' for n in gold_ins]+[f'.{n}(gold_{n})' for n in gold_outs] if golden else []))
checks='\n'.join(f'assert({n} === gold_{n}) else $fatal(1,"cfg %0d cycle %0d {n}",CFG,cycle);' for n in outs)
checks+='\n'+'\n'.join(f'assert(dut.{n} === gold.{n}) else $fatal(1,"cfg %0d cycle %0d {n}",CFG,cycle);' for n in ['valid_q','dirty_q','lru_q','state_ff'])
rand='\n'.join(f'{n} = $random(rng);' for n in all_ins if n not in ['i_clk','i_reset'])
# Exercise the accepted-hit update both ways at full capacity.
tb='''`include "arm925t_defines.svh"
`include "zap_defines.svh"
module test #(parameter CFG=0)(output logic done);
localparam WAYS=2, CACHE_LINE=16, CACHE_SIZE=`ARM925T_CACHE_BYTES;
'''+decl+f'''
// The reference needs the firmware's 256-set maintenance index explicitly.
gold_cache_tag_ram #(.INDEX_SIZE(8192),.SHORT_READ(1'b1),.WAYS(WAYS),.CACHE_SIZE(CACHE_SIZE),.CACHE_LINE(CACHE_LINE),.ACCEPTED_HIT_UPDATE(CFG%2)) gold ({con(True)});
arm925t_cache_tag_ram #(.WAYS(WAYS),.CACHE_LINE(CACHE_LINE),.ACCEPTED_HIT_UPDATE(CFG%2)) dut ({con(False)});
integer rng=32'h187a62+CFG,cycle;
integer hits=0,held=0,cleans=0,clears=0,lines=0,hum=0,collisions=0;
task tick;
 i_clk=0; #5; i_clk=1; #5;
 {checks}
 if(dut.o_cache_hit)hits++;
 if(i_hold)held++;
 if(dut.tag_ram_clean)cleans++;
 if(dut.tag_ram_clear)clears++;
 if(dut.line_clear)lines++;
 if(i_accepted_hit&&i_hold)hum++;
 if(!i_hold&&dut.tag_ram_wr_en&&dut.rd_set==dut.tag_ram_wr_addr)collisions++;
endtask
initial begin
 done=0; i_clk=0; i_reset=1;
 {rand}
 i_hold=0; tick(); i_reset=0;
 for(cycle=0;cycle<200000;cycle++) begin
  {rand}
  i_cache_line={{$random(rng),$random(rng),$random(rng),$random(rng)}};
  i_cache_tag='0;
  i_hold=($random(rng)&3)==0;
  i_address=32'($random(rng)&16383);
  i_address_nxt=cycle%3==0 ? i_address : 32'($random(rng)&16383);
  i_lookup_address=i_address;
  i_lookup_check_address=i_address_nxt;
  i_accepted_address=cycle%2==0?i_address:i_address_nxt;
  i_cache_en=cycle%5000!=4999;
  // Keep maintenance requests long enough to complete, separated by an
  // idle interval. Exercise both VA and index line operations.
  i_cache_clean_req=cycle%5000>=3000 && cycle%5000<4000;
  i_cache_inv_req=cycle%5000>=4000 && cycle%5000<4010;
  i_line_req=cycle%5000>=4500 && cycle%5000<4800;
  i_line_addr=32'h400; i_line_op=2'(cycle/5000); i_line_va=1'(cycle/10000);
  i_wb_ack=($random(rng)&3)!=0;
  // A fill/install interval permits at most one coincident LRU hit/fill
  // pair before the deferred entry drains; arbitrary continuous installs
  // are outside the shared cache FSM contract.
  i_cache_tag_wr_en=i_cache_tag_wr_en&&(cycle%4==0);
  i_accepted_hit=i_accepted_hit&&(cycle%4==0);
  i_access=i_access&&(cycle%4==0);
  if(cycle<32768) begin
   // Initialize all lines with every single-byte mask, collision and hold.
   i_idle=0; i_cache_tag_wr_en=1; i_accepted_hit=0; i_access=0; i_cache_way=1'(cycle>>10);
   i_address=32'((cycle&1023)<<4); i_address_nxt=i_address;
   i_cache_line_ben=16'(1<<(cycle>>11));
  end
  tick();
 end
 // Drain a complete dirty walk, then explicitly invalidate. Random
 // traffic above may leave the walker busy past a short request window.
 i_reset=1; tick(); i_reset=0;
 i_cache_tag_wr_en=1; i_cache_line_ben='1; i_cache_tag_dirty=1;
 i_cache_en=1; i_idle=0; i_access=0;
 i_cache_clean_req=0; i_cache_inv_req=0; i_line_req=0; i_hold=0;
 for(int n=0;n<64;n++)begin i_address=32'(n<<4); tick(); end
 i_cache_tag_wr_en=0; i_cache_line_ben=0;
 i_accepted_hit=0; i_hold=0; i_wb_ack=1; i_line_req=0;
 i_cache_inv_req=0; i_cache_clean_req=1;
 repeat(20000)tick();
 i_cache_clean_req=0; repeat(4000)tick();
 i_line_req=1; i_line_op=3; i_line_va=0; i_line_way=i_cache_way; i_line_addr=0;
 repeat(64)tick(); i_line_req=0; repeat(8)tick();
 i_cache_inv_req=1; repeat(16)tick();
 $display("cfg %0d hit/hold/clean/clear/line/HUM/collision %0d %0d %0d %0d %0d %0d %0d",CFG,hits,held,cleans,clears,lines,hum,collisions);
 assert(hits>100&&held>100&&cleans>10&&clears>0&&lines>0&&hum>100&&collisions>100) else $fatal(1,"coverage");
 done=1;
end
endmodule
module short_miter;
wire [1:0] done;
test #(.CFG(0)) a(done[0]);
test #(.CFG(1)) b(done[1]);
initial begin wait(&done); $display("PASS: old/new cache edges at 32 KiB, all common outputs and registered metadata"); $finish; end
endmodule
'''
(b/'tb.sv').write_text(tb)
args=[sim, 'verilator','--binary','--timing','--assert','-Wno-fatal','--top-module','short_miter','-j','6','--Mdir',str(b/'obj'),'-I'+str(root/'rtl/cpu'),'-I'+str(b),str(b/'tb.sv'),str(b/'gold.sv'),str(root/'rtl/cpu/arm925t_cache_tag_ram.sv'),str(root/'rtl/cpu/arm925t_ram.sv'),
      str(root/'sim/stubs/altsyncram.sv')]   # the RAMs are Altera's megafunction; the bench's model of it
with (b/'build.log').open('w') as f:subprocess.run(args,stdout=f,stderr=subprocess.STDOUT,check=True)
with (b/'run.log').open('w') as f:subprocess.run([sim, str(b/'obj/Vshort_miter')],stdout=f,stderr=subprocess.STDOUT,check=True)
print((b/'run.log').read_text())
