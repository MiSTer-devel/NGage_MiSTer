#!/usr/bin/env python3
"""The fits of several trees beside the first one's, seed for seed.

    tools/fit_compare.py [--fam] [--seeds a,b,..] BASE NAME...

Reads build/sweeps/t-NAME-sSEED/ (tools/fit_remote.sh). For each tree and
seed: the worst setup slack at the two slow corners, the total negative
slack and the failing endpoints at each (tools/timing_detail.tcl), the
least hold slack, ALMs, registers and block RAMs; then the means, and
against BASE on the seeds both have: the mean change of the worse corner's
slack and of the totals. --fam adds the path families of
timing-detail/families.tsv. One tree is one synthesis result: its seeds
share that result's luck, so two trees' means differ by more than the
change between them is worth unless several trees of the same logic say
how much (docs/PROGRESS-LOG.md, 2026-11-16 and 2026-12-02).
"""
import sys, re, statistics as st
from pathlib import Path
root = Path(__file__).resolve().parents[1] / 'build/sweeps'
args = sys.argv[1:]
fam = '--fam' in args
only = None
if '--seeds' in args:
    only = set(int(x) for x in args[args.index('--seeds') + 1].split(','))
    del args[args.index('--seeds'):args.index('--seeds') + 2]
names = [a for a in args if not a.startswith('--')]

def load(name):
    out = {}
    for d in sorted(root.glob(f't-{name}-s*')):
        m = re.fullmatch(rf'(t)-{re.escape(name)}-s(\d+)', d.name)
        if not m or not (d / 'timing-corners.tsv').exists(): continue
        seed = int(m.group(2))
        if only and seed not in only: continue
        r = {'where': m.group(1)}
        for line in (d / 'timing-corners.tsv').read_text().splitlines()[1:]:
            c, check, slack = line.split('\t')
            key = ('s100' if '100C' in c else 'sm40') if c.lower().startswith('slow') else ('f100' if '100C' in c else 'fm40')
            r[key + '_' + check] = float(slack)
        t = d / 'timing-detail/totals.tsv'
        if t.exists():
            for line in t.read_text().splitlines()[1:]:
                c, wns, tns, n = line.split('\t')
                key = ('s100' if '100C' in c else 'sm40') if c.lower().startswith('slow') else ('f100' if '100C' in c else 'fm40')
                r[key + '_tns'] = float(tns); r[key + '_n'] = int(n)
        f = d / 'NGage.fit.summary'
        if f.exists():
            s = f.read_text()
            g = lambda pat: (re.search(pat, s) or [None, '?'])[1].replace(',', '')
            r['alm'] = g(r'Logic utilization \(in ALMs\) : ([\d,]+)'); r['reg'] = g(r'Total registers : ([\d,]+)')
            r['m10k'] = g(r'Total RAM Blocks : ([\d,]+)'); r['bits'] = g(r'Total block memory bits : ([\d,]+)')
        fm = d / 'timing-detail/families.tsv'
        r['fam'] = {}
        if fm.exists():
            for line in fm.read_text().splitlines()[1:]:
                p = line.split('\t')
                key = ('s100' if '100C' in p[0] else 'sm40')
                if len(p) >= 5 and p[2] not in ('absent', 'none'):
                    r['fam'][(key, p[1])] = (float(p[2]), int(p[3]), float(p[4]), int(p[5]), float(p[6]), float(p[7]))
        # hold and the rest: the least over the corners
        r['hold'] = min(v for k, v in r.items() if k.endswith('_hold'))
        r['rec'] = min([v for k, v in r.items() if k.endswith('_recovery')] or [float('nan')])
        r['rem'] = min([v for k, v in r.items() if k.endswith('_removal')] or [float('nan')])
        out[seed] = r
    return out

data = {n: load(n) for n in names}
base = data[names[0]]
def worse(r): return min(r['s100_setup'], r['sm40_setup'])
for n in names:
    d = data[n]
    seeds = sorted(d)
    if not seeds: print(f'== {n}: no results'); continue
    print(f'== {n}: {len(seeds)} seeds')
    print('  seed  src  100C     -40C     TNS100   n100   TNS-40   n-40   hold    ALMs   regs   M10K')
    for s in seeds:
        r = d[s]
        print('  %-5d %s   %7.3f  %7.3f  %8.1f %5s  %8.1f %5s  %6.3f  %s  %s  %s' % (s, r['where'], r['s100_setup'], r['sm40_setup'],
              r.get('s100_tns', float('nan')), r.get('s100_n', '?'), r.get('sm40_tns', float('nan')), r.get('sm40_n', '?'), r['hold'],
              r.get('alm', '?'), r.get('reg', '?'), r.get('m10k', '?')))
    common = [s for s in seeds if s in base]
    def mean(key, dd, ss): 
        v = [dd[s][key] for s in ss if key in dd[s]]
        return st.mean(v) if v else float('nan')
    w = [worse(d[s]) for s in seeds]
    print('  all %d seeds: worse corner mean %.3f, best %.3f, worst %.3f | TNS100 mean %.1f | endpoints100 mean %.0f' % (
        len(seeds), st.mean(w), max(w), min(w), mean('s100_tns', d, seeds), mean('s100_n', d, seeds)))
    if n != names[0] and common:
        dw = [worse(d[s]) - worse(base[s]) for s in common]
        print('  against %s on %d common seeds (%s): worse-corner slack %+.3f mean (%d better, %d worse); TNS100 %.1f -> %.1f; endpoints100 %.0f -> %.0f; TNS-40 %.1f -> %.1f; endpoints-40 %.0f -> %.0f' % (
            names[0], len(common), ','.join(map(str, common)), st.mean(dw), sum(x > 0 for x in dw), sum(x < 0 for x in dw),
            mean('s100_tns', base, common), mean('s100_tns', d, common), mean('s100_n', base, common), mean('s100_n', d, common),
            mean('sm40_tns', base, common), mean('sm40_tns', d, common), mean('sm40_n', base, common), mean('sm40_n', d, common)))
if fam:
    fams = []
    for n in names:
        for r in data[n].values():
            for k in r['fam']:
                if k[0] == 's100' and k[1] not in fams: fams.append(k[1])
    print('\nfamilies at slow 100C, means over the seeds common with %s: worst slack / failing endpoints / their slack summed / worst path levels, cell, wire' % names[0])
    for f in fams:
        print('  ' + f)
        for n in names:
            d = data[n]; ss = [s for s in d if s in base and ('s100', f) in d[s]['fam']]
            if not ss: print('     %-12s absent' % n); continue
            v = [d[s]['fam'][('s100', f)] for s in ss]
            print('     %-12s %7.3f (worst %7.3f)  %6.1f  %8.1f   lv %.1f cell %.2f wire %.2f  [%d seeds]' % (n, st.mean(x[0] for x in v), min(x[0] for x in v),
                  st.mean(x[1] for x in v), st.mean(x[2] for x in v), st.mean(x[3] for x in v), st.mean(x[4] for x in v), st.mean(x[5] for x in v), len(ss)))
