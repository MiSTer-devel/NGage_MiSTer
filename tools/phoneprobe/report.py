#!/usr/bin/env python3
"""Read QDProbe's result.txt: figures in processor clocks, one file or two side by side.

usage: report.py RESULT.txt [OTHER.txt]

A timed line of the file is  name p1 p2 : iters units ticks ps  (probe.c).
The clock comes from the file itself: the loop with eight adds against the
loop with none takes eight clocks more a turn (an add is one clock on an
ARM9). Everything else is then given in clocks of that file's own clock, so
a phone and a core at different clock rates compare directly.
"""
import sys


def load(path):
    timed, other = {}, []
    for line in open(path, encoding='latin-1'):
        f = line.split()
        if not f:
            continue
        if ':' in f and len(f) - f.index(':') == 5 and f.index(':') == 3:
            iters, units, ticks, ps = (int(v) for v in f[4:])
            # a loop measured twice: the faster reading (other threads only add time)
            key = (f[0], int(f[1]), int(f[2]))
            if ticks and (key not in timed or ps < timed[key]['ps']):
                timed[key] = dict(iters=iters, units=units, ticks=ticks, ps=ps)
        else:
            other.append(f)
    return timed, other


def clock_ps(timed):
    try:
        l0, l4, l8 = (timed[('cpu.loop', 0, 0)]['ps'], timed[('cpu.loop_add', 4, 0)]['ps'],
                      timed[('cpu.loop_add', 8, 0)]['ps'])
    except KeyError:
        return None
    # eight adds over the widest span; the first four must cost about what the second four do,
    # or the loop is not what it seems
    ck = (l8 - l0) / 8
    return ck if ck > 0 and abs((l4 - l0) - (l8 - l4)) < 0.4 * ck else None


CPU_NOTES = {
    'cpu.loop': 'subs, bne taken',
    'cpu.loop_add': 'p1 adds, subs, bne taken',
    'cpu.thumb_loop': 'subs, bne taken, in Thumb',
    'cpu.branch_not_taken': 'cmp, 4 branches not taken, subs, bne',
    'cpu.branch_taken': '4 branches taken, subs, bne',
    'cpu.branch_pattern': 'movs, branch (0 never, 1 always, 2 alternating, 3 a 32-bit pattern), [add], subs, bne',
    'cpu.branch_random': 'movs, eorcs, branch on a random bit, [add], subs, bne',
    'cpu.branch_random_ref': 'the same without the branch',
    'cpu.mul': '4 mul with a multiplier of p1 bits, subs, bne',
    'cpu.mul_neg': '4 mul by -128, subs, bne',
    'cpu.mla': '4 mla, subs, bne',
    'cpu.umull': '4 umull, subs, bne',
    'cpu.smull': '4 smull, subs, bne',
    'cpu.smlal': '4 smlal, subs, bne',
    'cpu.ldr_use': '4 (ldr, add using it), subs, bne',
    'cpu.ldr_nouse': '4 (ldr, add not using it), subs, bne',
    'cpu.ldrb_use': '4 (ldrb, add using it), subs, bne',
    'cpu.ldrb_nouse': '4 (ldrb, add not using it), subs, bne',
    'cpu.ldrsh_use': '4 (ldrsh, add using it), subs, bne',
    'cpu.ldr_chase': '4 ldr, each the next one\'s address, subs, bne',
    'cpu.str': '4 str, subs, bne',
    'cpu.stm_ldm': 'stm of 8, ldm of 8, subs, bne',
    'cpu.call_bx': 'bl, bx lr, subs, bne',
    'cpu.call_mov': 'bl, mov pc lr, subs, bne',
    'cpu.ldr_pc': 'ldr pc, subs, bne',
    'cpu.shift_reg': '4 mov with a register shift, subs, bne',
    'cpu.exec_call': 'User::TickCount(), and the loop around it',
}


def main():
    files = [load(p) for p in sys.argv[1:3]]
    clocks = [clock_ps(t) for t, _ in files]
    for path, (timed, other), ck in zip(sys.argv[1:], files, clocks):
        print(f'== {path}')
        for f in other:
            if f[0] in ('qdprobe', 'tick_us', 'datachunk', 'codechunk', 'memoryinfo', 'fastcounter', 'done') or f[0].startswith('io.'):
                print('  ', ' '.join(f))
        if ck:
            print(f'   clock: {ck:.0f} ps a cycle = {1e6 / ck:.2f} MHz (from the add loops)')
        else:
            print('   clock: not measured; figures below are in picoseconds')
    print()
    names = []
    for timed, _ in files:
        for key in timed:
            if key not in names:
                names.append(key)
    group = None
    for key in names:
        g = key[0].split('.')[0]
        if g != group:
            group = g
            unit = 'clocks' if all(clocks) else 'ps'
            print(f'-- {g}: {unit} a unit' + (' (file 1, file 2, ratio)' if len(files) == 2 else ''))
        vals = []
        for (timed, _), ck in zip(files, clocks):
            r = timed.get(key)
            vals.append(None if r is None or not r['ticks'] else r['ps'] / ck if all(clocks) else r['ps'])
        cells = ' '.join('       -' if v is None else f'{v:8.2f}' for v in vals)
        if len(vals) == 2 and vals[0] and vals[1]:
            cells += f'  x{vals[1] / vals[0]:.2f}'
        label = f'{key[0]} {key[1]} {key[2]}'
        note = CPU_NOTES.get(key[0], '')
        print(f'{label:28s} {cells}  {note}')


if __name__ == '__main__':
    main()
