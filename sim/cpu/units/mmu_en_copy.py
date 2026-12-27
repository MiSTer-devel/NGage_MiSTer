#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Check CP15's separate instruction and data copies of MMU enable and C3.

Use arbitrary initial state and inputs.
The copies must agree after one clock, even during reset. Delay each
copy in turn and require a counterexample for the modified circuit.
"""
import os
from pathlib import Path
import re
import subprocess

root = Path(__file__).resolve().parents[3]
out = root / 'sim/cpu/build/mmu-en-copy'
out.mkdir(parents=True, exist_ok=True)
cpu = root / 'rtl/cpu'
source = (cpu / 'arm925t_cp15.sv').read_text()
end = source.rindex('endmodule')
check = '\talways @* assert(o_mmu_en == o_mmu_en_d && o_dac == o_dac_d);\n'
proof = source[:end] + check + source[end:]
yosys = ['yosys', '-m', os.environ.get('YOSYS_SLANG', 'slang'), '-p']
command = (f'read_slang --top arm925t_cp15 -I{cpu} %s; prep -top arm925t_cp15; '
           'flatten; memory_map; chformal -lower; sat -seq 2 -prove-asserts -prove-skip 1 -verify')
(out / 'proof.sv').write_text(proof)
with (out / 'proof.log').open('w') as log:
    subprocess.run([*yosys, command % 'proof.sv'], cwd=out, stdout=log, stderr=subprocess.STDOUT, check=True)
assert 'SUCCESS!' in (out / 'proof.log').read_text()
for name, src in [('o_mmu_en', 'r[1][0]'), ('o_dac', 'r[3]')]:
    assert re.search(rf'\b{name}\s*<=\s*{re.escape(src)};', proof)
    late, count = re.subn(rf'\b{name}_d\s*<=\s*{re.escape(src)};', f'{name}_d <= {name};', proof)
    assert count == 1
    (out / 'broken.sv').write_text(late)
    broken = subprocess.run([*yosys, command % 'broken.sv'], cwd=out, capture_output=True, text=True)
    assert broken.returncode != 0 and 'FAIL' in broken.stdout.upper(), 'proof accepted delayed ' + name
print('PASS: I and D copies of MMU enable and C3 match after any clock, from any state')
