#!/usr/bin/env python3
"""One build's figures as JSON, and several builds' as a table.

    tools/ci_summary.py leg SEED OUT.json    in a finished build's tree
    tools/ci_summary.py table DIR [ARTIFACTS.tsv RUN_URL]
                                             every *.json under DIR, as Markdown

leg reads build/timing-corners.tsv (tools/report_timing.tcl),
build/timing-detail/totals.tsv (tools/timing_detail.tcl) and
output_files/NGage.fit.summary. table prints one row a seed, then the mean
and the best seed by the worse of the two slow corners. With ARTIFACTS.tsv
(the run's artifacts, a name and an id a line) and the run's address, each
row links its build's timing reports and core. It exits 1 when there is no
build to show or one has no setup slack.
.github/workflows/ci_build.yml runs both for a pull request's builds.

The menu's version string (rtl/version.vh) is part of the logic, so a
seed's figures hold for one version date: with the same date, builds of
different days compare (docs/BUILDING.md).
"""
import json
import re
import statistics
import sys
from pathlib import Path


def corner_key(name):
    slow = name.lower().startswith('slow')
    hot = '100C' in name
    return ('s' if slow else 'f') + ('100' if hot else 'm40')


def leg(seed, out):
    r = {'seed': int(seed)}
    corners = Path('build/timing-corners.tsv')
    if corners.exists():
        least = {}
        for line in corners.read_text().splitlines()[1:]:
            name, check, slack = line.split('\t')
            slack = float(slack)
            if check == 'setup':
                r['setup_' + corner_key(name)] = slack
            least[check] = min(slack, least.get(check, slack))
        for check in ('hold', 'recovery', 'removal'):
            if check in least:
                r[check] = least[check]
    totals = Path('build/timing-detail/totals.tsv')
    if totals.exists():
        for line in totals.read_text().splitlines()[1:]:
            name, _, tns, n = line.split('\t')
            r['tns_' + corner_key(name)] = float(tns)
            r['n_' + corner_key(name)] = int(n)
    summary = Path('output_files/NGage.fit.summary')
    if summary.exists():
        text = summary.read_text()
        for key, pattern in (('alm', r'Logic utilization \(in ALMs\) : ([\d,]+)'),
                             ('reg', r'Total registers : ([\d,]+)'),
                             ('m10k', r'Total RAM Blocks : ([\d,]+)'),
                             ('dsp', r'Total DSP Blocks : ([\d,]+)')):
            m = re.search(pattern, text)
            if m:
                r[key] = int(m.group(1).replace(',', ''))
    Path(out).write_text(json.dumps(r, indent=1) + '\n')


COLUMNS = (('Setup, slow 100C', 'setup_s100', 'ns'), ('Setup, slow -40C', 'setup_sm40', 'ns'),
           ('Failing endpoints', 'n_s100', 'n'), ('Negative slack, total', 'tns_s100', 'tns'),
           ('Hold', 'hold', 'ns'), ('ALMs', 'alm', 'n'), ('Registers', 'reg', 'n'),
           ('M10K', 'm10k', 'n'))


def show(value, kind):
    if value is None:
        return '?'
    if kind == 'ns':
        return f'{value:.3f}'
    return f'{round(value):,}'


def downloads(seed, artifacts, run_url):
    """Links to a seed's artifacts: the reports (quartus-logs-seedN) and the core."""
    found = []
    for label, prefix in (('timing reports', 'quartus-logs'), ('core', 'NGage-rbf')):
        for name, ident in artifacts:
            if name.startswith(prefix) and name.endswith(f'-seed{seed}'):
                found.append(f'[{label}]({run_url}/artifacts/{ident})')
    return ', '.join(found) or '?'


def table(folder, artifacts=None, run_url=''):
    rows = sorted((json.loads(p.read_text()) for p in Path(folder).rglob('*.json')),
                  key=lambda r: r['seed'])
    if not rows:
        print('No build has figures to show.')
        return 1
    last = ' Downloads |' if artifacts else ''
    print('| Seed | ' + ' | '.join(c[0] for c in COLUMNS) + ' |' + last)
    print('|---' * (len(COLUMNS) + 1 + bool(artifacts)) + '|')
    for r in rows:
        print(f"| {r['seed']} | " + ' | '.join(show(r.get(k), kind) for _, k, kind in COLUMNS) + ' |'
              + (f" {downloads(r['seed'], artifacts, run_url)} |" if artifacts else ''))
    if len(rows) > 1:
        cells = []
        for _, k, kind in COLUMNS:
            have = [r[k] for r in rows if k in r]
            cells.append(show(statistics.mean(have), kind) if have else '?')
        print('| **mean** | ' + ' | '.join(cells) + ' |' + (' |' if artifacts else ''))
    timed = [r for r in rows if 'setup_s100' in r and 'setup_sm40' in r]
    print()
    if timed:
        worse = {r['seed']: min(r['setup_s100'], r['setup_sm40']) for r in timed}
        best = max(worse, key=worse.get)
        met = sum(worse[r['seed']] >= 0 and r.get('hold', 0) >= 0 for r in timed)
        print(f'Worse slow corner: {statistics.mean(worse.values()):.3f} ns on average, '
              f'best {worse[best]:.3f} ns (seed {best}). '
              f'104 MHz met by {met} of {len(rows)} builds.')
        print()
    print('Slack in ns; failing endpoints and total negative slack at slow 100C. '
          "A seed's figures hold for one version date (rtl/version.vh): builds with the same date compare, whatever day they ran. "
          + ('The timing reports of a seed (every failing endpoint, the path families, the insight files, '
             "Quartus's own reports) and its core are zip downloads for a signed-in reader."
             if artifacts else "Each seed's RBF and reports are in the run's artifacts."))
    return 0 if len(timed) == len(rows) else 1


if __name__ == '__main__':
    if len(sys.argv) == 4 and sys.argv[1] == 'leg':
        leg(sys.argv[2], sys.argv[3])
    elif len(sys.argv) == 3 and sys.argv[1] == 'table':
        sys.exit(table(sys.argv[2]))
    elif len(sys.argv) == 5 and sys.argv[1] == 'table':
        listed = [line.split('\t') for line in Path(sys.argv[3]).read_text().splitlines() if '\t' in line]
        sys.exit(table(sys.argv[2], listed, sys.argv[4]))
    else:
        sys.exit(__doc__)
