#!/usr/bin/env python3
"""Read QDBench's result.txt: processor clocks a window, one file or several side by side.

usage: report.py RESULT.txt [OTHER.txt ...]

A kernel's line is  k NAME PASS : ok WINDOWS UNITS TICKS TICKS-OF-NOTHING
(bench.c): WINDOWS windows took TICKS ticks, the same calls with nothing
behind them TICKS-OF-NOTHING. The difference is the kernel's own time. Of
two passes the faster reading counts (other threads only add time).

The clock comes from the file itself, as in QDProbe's report: the loop with
eight adds against the loop with none takes eight clocks more a turn. So a
phone and a core compare in clocks of their own, and what the system's
interrupts take of the time is in both sides of that division.
"""
import sys


def load(path):
    loops, kernels, tick_us, notes = {}, {}, 15625, []
    for line in open(path, encoding='latin-1'):
        f = line.split()
        if not f:
            continue
        if f[0] == 'tick_us':
            tick_us = int(f[1])
        elif f[0].startswith('cpu.') and len(f) == 8 and f[3] == ':':
            iters, units, ticks, ps = (int(v) for v in f[4:])
            key = (f[0], int(f[1]))
            if ticks and (key not in loops or ps < loops[key]):
                loops[key] = ps
        elif f[0] == 'k' and len(f) >= 5 and f[3] == ':':
            k = kernels.setdefault(f[1], dict(status='ok', units=0, run=None, nothing=None))
            if f[4] != 'ok':
                k['status'] = ' '.join(f[4:])
                continue
            windows, units, ticks, nothing = (int(v) for v in f[5:9])
            k['units'] = units
            run, nothing = ticks * tick_us * 1e6 / windows, nothing * tick_us * 1e6 / windows   # ps a window
            k['run'] = run if k['run'] is None else min(k['run'], run)
            k['nothing'] = nothing if k['nothing'] is None else min(k['nothing'], nothing)
            k['tick'] = 100 / ticks if ticks else 0     # what one tick is of the reading, in percent
        elif f[0] in ('qdbench', 'done', 'settle'):
            notes.append(' '.join(f))
    return loops, kernels, notes


def clock_ps(loops):
    try:
        l0, l4, l8 = loops[('cpu.loop', 0)], loops[('cpu.loop_add', 4)], loops[('cpu.loop_add', 8)]
    except KeyError:
        return None
    ck = (l8 - l0) / 8
    return ck if ck > 0 and abs((l4 - l0) - (l8 - l4)) < 0.4 * ck else None


def main():
    paths = sys.argv[1:]
    if not paths:
        sys.exit(__doc__)
    files = [load(p) for p in paths]
    clocks = [clock_ps(loops) for loops, _, _ in files]
    for n, (path, (_, _, notes), ck) in enumerate(zip(paths, files, clocks), 1):
        print(f'{n}: {path}')
        print('   ' + '; '.join(notes))
        print(f'   clock: {ck:.0f} ps a cycle = {1e6 / ck:.2f} MHz (from the add loops)' if ck
              else '   clock: not measured')
    if not all(clocks):
        sys.exit('a file without a clock: nothing to compare')
    names = []
    for _, kernels, _ in files:
        names += [name for name in kernels if name not in names]
    head = ''.join(f'{n:>12}' for n in range(1, len(files) + 1))
    ratio = ''.join(f'{f"{n}/1":>8}' for n in range(2, len(files) + 1))
    print(f'\nclocks a window (the kernel alone)\n{"":24}{head}{ratio}   a window is')
    for name in names:
        cells, values, units = '', [], 0
        for (_, kernels, _), ck in zip(files, clocks):
            k = kernels.get(name)
            if k is None:
                cells += f'{"-":>12}'
                values.append(None)
            elif k['run'] is None:
                cells += f'{k["status"][:11]:>12}'
                values.append(None)
            else:
                values.append((k['run'] - k['nothing']) / ck)
                cells += f'{values[-1]:12.0f}'
                units = k['units']
        for v in values[1:]:
            cells += f'{v / values[0]:8.3f}' if v and values[0] else f'{"-":>8}'
        print(f'{name:24}{cells}   {units} units')
    worst = max((k.get('tick', 0) for _, kernels, _ in files for k in kernels.values()), default=0)
    print(f'\nA reading is good to one tick of its run: {worst:.1f} % at the most here.')


if __name__ == '__main__':
    main()
