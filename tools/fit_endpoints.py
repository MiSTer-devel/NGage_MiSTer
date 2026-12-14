#!/usr/bin/env python3
"""Every failing endpoint of a tree's fits, grouped by register family.

    tools/fit_endpoints.py [--by to|from|pair] [--top N] [--corner 100c|40c] [--seeds a,b] NAME...

Reads build/sweeps/t-NAME-sSEED/timing-detail/endpoints-*.tsv
(tools/timing_detail.tcl through tools/fit_remote.sh). A group is the end
register's family (or the start's, or the pair): the name without indexes,
duplicates and retiming suffixes. Per group, summed over the fits: failing
endpoints, their slack summed, the worst slack, and the means of the logic
levels, cell delay and wire delay of the endpoints' worst paths. A wide
register or a RAM's many address registers count once a bit.
"""
import sys, re, collections
from pathlib import Path
root = Path(__file__).resolve().parents[1] / 'build/sweeps'
a = sys.argv[1:]
def opt(name, default):
    if name in a:
        i = a.index(name); v = a[i + 1]; del a[i:i + 2]; return v
    return default
by = opt('--by', 'to'); top = int(opt('--top', '25')); corner = opt('--corner', '100c'); seeds = opt('--seeds', '')
seeds = set(seeds.split(',')) if seeds else None
def fam(n):
    n = re.sub(r'~SynDup\w*|~DUPLICATE|_OTERM\d+|_NEW_REG\d+|~RTM\w*|~\d+|_RESYN\d+', '', n.strip())
    n = re.sub(r'\[\d+\]', '', n)
    parts = [p.split(':')[-1] for p in n.split('|')]
    parts = [p for p in parts if p not in ('emu', 'arm925t', 'u_top')]
    for i, p in enumerate(parts):
        if p.startswith('altsyncram') or p.startswith('altdpram') or p in ('u_ram', 'auto_generated'):
            port = re.sub(r'ram_block\d+a\d+~', '', parts[-1]); port = re.sub(r'\d+$', '', port)
            parts = parts[:i] + ['RAM:' + port]; break
    parts = [re.sub(r'\.(\w+)$', '', p) if p.startswith('a.') or p.startswith('d2_q') else p for p in parts]
    return '|'.join(parts[-4:])
for name in a:
    g = collections.defaultdict(list); nfit = 0
    for d in sorted(root.glob(f't-{name}-s*')):
        if seeds and d.name.rsplit('-s', 1)[1] not in seeds: continue
        f = next(iter(d.glob(f'timing-detail/endpoints-*-{"100c" if corner == "100c" else "40c"}-model.tsv')), None)
        if not f: continue
        nfit += 1
        for line in f.read_text().splitlines()[1:]:
            s, lv, cell, wire, fr, to = line.split('\t')
            k = fam(to) if by == 'to' else fam(fr) if by == 'from' else fam(fr) + ' -> ' + fam(to)
            g[k].append((float(s), int(lv), float(cell), float(wire), d.name))
    tot = sum(len(v) for v in g.values()); tns = sum(x[0] for v in g.values() for x in v)
    print(f'== {name}: {nfit} fits, {tot} failing endpoints, total negative slack {tns:.0f} ns (per fit: {tot/max(nfit,1):.0f}, {tns/max(nfit,1):.0f}); by {by}, slow {corner}')
    print('    n   fits     TNS   worst   lv  cell  wire  group')
    for k, v in sorted(g.items(), key=lambda kv: sum(x[0] for x in kv[1]))[:top]:
        n = len(v)
        print('%5d  %3d  %7.0f  %6.3f %4.1f %5.2f %5.2f  %s' % (n, len(set(x[4] for x in v)), sum(x[0] for x in v), min(x[0] for x in v),
              sum(x[1] for x in v)/n, sum(x[2] for x in v)/n, sum(x[3] for x in v)/n, k))
