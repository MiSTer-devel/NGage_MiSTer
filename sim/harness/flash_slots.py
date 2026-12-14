#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Check the three-cycle flash exceptions in NGage.sdc with Yosys and sv2v.

A multicycle path is safe here because both ends can only change on
the same enable, including during reset. Check every bit of each named
register for arbitrary inputs, prior contents and FSM states.
"""

from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / 'sim/build/flash-slots'
OUT.mkdir(parents=True, exist_ok=True)


def prove(name, source, top, sat, params=''):
    (OUT / f'{name}.v').write_text(source)
    script = (f'read_verilog -sv -noautowire {name}.v; {params}hierarchy -check -top {top}; '
              f'proc; flatten; setattr -unset init w:*; opt; memory; opt; '
              f'select -module {top}; sat -verify {sat}')
    subprocess.run(['yosys', '-ql', f'{name}.log', '-p', script], cwd=OUT, check=True)
    print(f'{name} passed')


def check_spacing():
    # Use the actual counter. Ignore its initial value to check every
    # phase. The two history bits are valid after two clocks.
    text = (ROOT / 'rtl/upp/ngage_mem.sv').read_text()
    if text.count('.flash_ce(flash_ce)') != 4:
        raise ValueError('Expected the same enable on UPP and the three NOR instances')
    phase = text[text.index('logic [1:0] flash_phase'):text.index('upp_bus bus (')]
    phase = phase.replace("flash_phase = 2'd0;", "flash_phase;")
    prove('spacing', f"""
module spacing(input clk, output early);
{phase}
reg [1:0] previous;
always @(posedge clk) previous <= {{previous[0], flash_ce}};
assign early = flash_ce && |previous;
endmodule
""", 'spacing', '-seq 3 -prove-skip 2 -prove early 0')


def check_hold(top, instance, files, count, params=None):
    constraints = (ROOT / 'NGage.sdc').read_text().split('set flash_index', 1)[1]
    fields = set(re.findall(re.escape(f'*{top}:{instance}|') + r'(\w+)', constraints))
    if len(fields) != count:
        raise ValueError(f'Review the flash constraints for {top} after a register change')
    names = '{' + ','.join(sorted(fields)) + '}'
    src = subprocess.check_output(['sv2v', '-DSYNTHESIS', '--top', top,
                                  *[str(ROOT / f) for f in files]], text=True)
    i = src.index('endmodule', src.index(f'module {top} ('))
    src = src[:i] + f"""
(* keep *) wire [$bits({names})-1:0] slots = {names};
(* keep *) reg [$bits(slots)-1:0] previous_slots;
always @(posedge clk) previous_slots <= slots;
(* keep *) wire changed = previous_slots != slots;
""" + src[i:]
    name = top
    options = ''
    if params:
        aw, nem4 = params
        name += f'-{aw}-{nem4}'
        options = f'chparam -set AW {aw} -set NEM4_C_DRIVE {nem4} {top}; '
    prove(name, src, top, '-seq 2 -set-at 1 flash_ce 0 -prove-skip 1 -prove changed 0', options)


check_spacing()
check_hold('upp_bus', 'bus', ['rtl/upp/upp_bus.sv', 'rtl/mem/bram32.sv', 'rtl/board/sdp_ram.sv'], 7)
for config in [(23, 0), (22, 1), (22, 0)]:
    check_hold('nor_flash', 'flash_cs*', ['rtl/board/nor_flash.sv', 'rtl/board/nor_sector_ram.sv',
                                         'sim/stubs/altdpram.sv'], 9, config)
