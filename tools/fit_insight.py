#!/usr/bin/env python3
"""Where a tree's failing paths run: clock regions, funnels and wire.

    tools/fit_insight.py [--top N] [--seeds a,b] NAME...

Reads build/sweeps/t-NAME-sSEED/timing-insight/ (tools/timing_insight.tcl,
which the workflow runs after a fit). For each tree, as means a fit over
its fits, at the slow 100C corner:

  - failing endpoints, and of the register-to-register ones how many
    cross a spine clock region. The device's global clock tree is split
    into regions; the timing analyzer charges a pair of registers in two
    regions about 0.4 ns more clock skew than a pair in one (it removes
    clock pessimism only as far as the two clock paths are common). A pair
    counts as crossing when its skew is under -0.3 ns.
  - funnels: the combinational nodes that the worst paths of the most
    failing endpoints pass, by endpoints a fit (a node's "~N" suffix is
    dropped, so that fits of different netlists line up).
  - wire: its share of the data delay, and how far the paths run against
    the straight distance from start to end.
"""
import sys, re, csv, collections, statistics as st
from pathlib import Path
root = Path(__file__).resolve().parents[1] / 'build/sweeps'
a = sys.argv[1:]
def opt(name, default):
    if name in a:
        i = a.index(name); v = a[i + 1]; del a[i:i + 2]; return v
    return default
top = int(opt('--top', '14')); seeds = opt('--seeds', '')
seeds = set(seeds.split(',')) if seeds else None
def short(n):
    n = re.sub(r'emu:emu\||arm925t:arm925t\|arm925t_top:u_top\||emu\|arm925t\|u_top\||^emu\|', '', n)
    return re.sub(r'[A-Za-z_0-9]+:', '', n)
def xy(loc):
    m = re.search(r'_X(\d+)_Y(\d+)', loc or '')
    return (int(m.group(1)), int(m.group(2))) if m else None
def kind(loc): return re.sub(r'_X.*', '', loc or '?')
for name in a:
    fits = 0; n_fail = []; n_ff = []; n_cross = []; skews = []
    funnel = collections.Counter(); fslack = collections.Counter(); wire = cell = 0.0; ratio = []
    for d in sorted(root.glob(f't-{name}-s*')):
        if seeds and d.name.rsplit('-s', 1)[1] not in seeds: continue
        pf = d / 'timing-insight/paths.tsv'; hf = d / 'timing-insight/hops.tsv'
        if not pf.exists() or not hf.exists(): continue
        fits += 1
        hops = collections.defaultdict(list)
        for r in csv.DictReader(hf.open(), delimiter='\t'): hops[r['path']].append(r)
        rows = list(csv.DictReader(pf.open(), delimiter='\t'))
        n_fail.append(len(rows)); ff = cross = 0
        for r in rows:
            hs = hops.get(r['path'], [])
            locs = [h['location'] for h in hs if h['location']]
            if locs and kind(locs[0]) == 'FF' and kind(locs[-1]) == 'FF':
                ff += 1; s = float(r['clock_skew']); skews.append(s)
                if s < -0.3: cross += 1
            start = max((i for i, h in enumerate(hs) if h['type'] == 'utco'), default=None)
            if start is None: continue
            data = hs[start:]; seen = set()
            for h in data:
                if h['type'] == 'ic': wire += float(h['incr'])
                elif h['type'] == 'cell':
                    cell += float(h['incr'])
                    if h['node'].endswith('|combout'):
                        node = re.sub(r'~\d+$', '', short(h['node'][:-8]))
                        if node not in seen:
                            seen.add(node); funnel[node] += 1; fslack[node] += float(r['slack'])
            pts = [xy(h['location']) for h in data if xy(h['location'])]
            if len(pts) >= 2:
                run = sum(abs(p[0] - q[0]) + abs(p[1] - q[1]) for p, q in zip(pts, pts[1:]))
                direct = abs(pts[0][0] - pts[-1][0]) + abs(pts[0][1] - pts[-1][1])
                if direct: ratio.append(run / direct)
        n_ff.append(ff); n_cross.append(cross)
    if not fits:
        print(f'== {name}: no fits with timing-insight'); continue
    print(f'== {name}: {fits} fits, {st.mean(n_fail):.0f} failing endpoints a fit')
    print(f'   register to register: {st.mean(n_ff):.0f} a fit, {100 * sum(n_cross) / max(1, sum(n_ff)):.0f} % across spine clock regions; '
          f'mean clock skew {st.mean(skews):+.3f} ns' if skews else '   no register-to-register endpoints')
    print(f'   wire {100 * wire / max(1e-9, wire + cell):.0f} % of the data delay; a path runs {st.median(ratio):.2f} x the straight distance (median)' if ratio else '')
    print('   funnels (endpoints a fit, their slack summed a fit, node):')
    for node, c in funnel.most_common(top):
        print(f'   {c / fits:8.1f} {fslack[node] / fits:9.1f}  {node}')
