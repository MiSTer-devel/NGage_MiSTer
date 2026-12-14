#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Check CP15's separate instruction and data copies of MMU enable and C3.

Use the CPU's sv2v conversion and arbitrary initial state and inputs.
The copies must agree after one clock, even during reset. Delay each
copy in turn and require a counterexample for the modified circuit.
"""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[3]
out = root / 'sim/cpu/build/mmu-en-copy'
out.mkdir(parents=True, exist_ok=True)
verilog = subprocess.check_output(['sv2v', '-I', str(root / 'rtl/cpu'), '--top=arm925t_cp15',
                                   str(root / 'rtl/cpu/arm925t_cp15.sv')], text=True)
assert verilog.count('o_mmu_en_d <= r[1][0];') == 1 and verilog.count('o_mmu_en <= r[1][0];') == 1
end = verilog.index('endmodule', verilog.index('module arm925t_cp15'))
check = '\talways @* assert(o_mmu_en == o_mmu_en_d && o_dac == o_dac_d);\n'
command = 'read_verilog -formal %s; prep -top arm925t_cp15; flatten; memory_map; chformal -lower; ' \
          'sat -seq 2 -prove-asserts -prove-skip 1 -verify'
(out / 'proof.v').write_text(verilog[:end] + check + verilog[end:])
with (out / 'proof.log').open('w') as log:
    subprocess.run(['yosys', '-p', command % 'proof.v'], cwd=out, stdout=log, stderr=subprocess.STDOUT, check=True)
assert 'SUCCESS!' in (out / 'proof.log').read_text()
for expr, replacement in [('o_mmu_en_d <= r[1][0];', 'o_mmu_en_d <= o_mmu_en;'),
                          ('o_dac_d <= r[3];', 'o_dac_d <= o_dac;')]:
    assert verilog.count(expr) == 1
    late = verilog[:end].replace(expr, replacement)
    (out / 'broken.v').write_text(late + check + verilog[end:])
    broken = subprocess.run(['yosys', '-p', command % 'broken.v'], cwd=out, capture_output=True, text=True)
    assert broken.returncode != 0 and 'FAIL' in broken.stdout.upper(), 'proof accepted ' + replacement
print('PASS: I and D copies of MMU enable and C3 match after any clock, from any state')
