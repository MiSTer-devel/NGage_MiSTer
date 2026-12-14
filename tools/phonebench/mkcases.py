#!/usr/bin/env python3
"""Write QDBench's kernel table (cases.c) from the payload bench's own cases.

usage: mkcases.py --rom core.bin --spmark-dir DIR --fixtures DIR -o cases.c

The three inputs are the payload bench's (sim/cpu/payload-bench/README.md):
the decoded NEM-4 factory core.bin, the folder with 3DTEST.DLL,
libGLES_CM.dll and TEST.JPG, and the root of the three game folders. The
cases, their input data and their expected results are taken from the
bench's modules. QDBench also runs transpose4, which needs the phone's
page layout for a meaningful measurement.

What goes into the table of a program's code is what the kernels use of it
and nothing else: the instructions they execute and the words they read,
found by running each case once in Unicorn. Code that the bench takes from
the original N-Gage's ROM (the signed divide of EUser.dll, two functions of
FbsCli.dll, the error diffusion of MediaServerVideo.dll) is not copied: the
phone runs its own ROM's, found there by file name and ordinal or offset.

Needs Unicorn and Pillow, as the bench does. Files are read as data only.
"""
import argparse
import hashlib
import struct
import sys
import zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / 'sim/cpu/payload-bench'))
import game  # noqa: E402
import jpeg_workload  # noqa: E402
import monkey  # noqa: E402
import sega_scan  # noqa: E402
import workloads  # noqa: E402

RAM, RAM_SIZE = 0x80000000, 0x40000
LINK, LINK_SPAN = 0x10000000, 0x100000
ROM = 0x50000000
PAGE = 0x1000
SHIM = 16                       # bytes of the way back that bench.c writes behind a loop
SMALL = 256                     # a blob up to this size is kept whole and may hold addresses
DLLS = ('EUser.dll', 'FbsCli.dll', 'MediaServerVideo.dll')
GLES_DIVIDE = (0x199a0, 'EUser.dll', 1514)      # the import slot run.py links by hand


def rom_files(rom):
    """name -> (address, size) of every file in the ROM's directory tree"""
    u = lambda o: struct.unpack_from('<I', rom, o)[0]
    out = {}

    def walk(d, depth=0):
        p, end = d + 4, d + 4 + u(d)
        while p < end:
            size, addr = struct.unpack_from('<iI', rom, p)
            att, nlen = rom[p + 8], rom[p + 9]
            name = rom[p + 10:p + 10 + 2 * nlen].decode('utf-16-le', 'replace')
            if att & 0x10:
                if depth < 16:
                    walk(addr - ROM, depth + 1)
            else:
                out.setdefault(name.lower(), (addr, size))
            p += (10 + 2 * nlen + 3) & ~3

    walk(u(u(0x94) - ROM + 8) - ROM)
    return out


def e32_relocs(raw):
    """offsets in the code section of the words the loader adds the load address to"""
    h = struct.unpack_from('<31I', raw)
    if not h[28]:
        return set()
    size, count = struct.unpack_from('<II', raw, h[28])
    p, end, out = h[28] + 8, h[28] + 8 + size, set()
    while p < end:
        page, block = struct.unpack_from('<II', raw, p)
        for (e,) in struct.iter_unpack('<H', raw[p + 8:p + block]):
            if e >> 12:
                out.add(page + (e & 0xfff))
        p += block
    assert len(out) == count
    return {o for o in out if o < h[12]}


def trace(case, code, euser):
    """run one SPMark or GLES case as the bench's oracle does; the bytes of the program it uses"""
    from unicorn import Uc, UC_ARCH_ARM, UC_MODE_ARM, UC_HOOK_CODE, UC_HOOK_MEM_READ
    from unicorn.arm_const import UC_ARM_REG_CPSR, UC_ARM_REG_LR, UC_ARM_REG_PC, UC_ARM_REG_R0, UC_ARM_REG_SP
    cpu = Uc(UC_ARCH_ARM, UC_MODE_ARM)
    cpu.mem_map(LINK, LINK_SPAN)
    cpu.mem_write(LINK, bytes(code))
    cpu.mem_map(workloads.ROM_BASE, 0x100000)
    cpu.mem_write(workloads.ROM_BASE, euser)
    cpu.mem_map(RAM, RAM_SIZE)
    cpu.mem_map(0, 0x10000)
    for address, data in case['writes']:
        cpu.mem_write(address, data)
    cpu.reg_write(UC_ARM_REG_CPSR, 0x13)
    cpu.reg_write(UC_ARM_REG_SP, 0x8001b000)
    used = set()

    def executed(c, address, size, _):
        if address == 0x1000:
            c.emu_stop()
        elif LINK <= address < LINK + LINK_SPAN:
            used.update(range(address - LINK, address - LINK + size))

    def read(c, access, address, size, value, _):
        if LINK <= address < LINK + LINK_SPAN:
            used.update(range(address - LINK, address - LINK + size))

    cpu.hook_add(UC_HOOK_CODE, executed)
    cpu.hook_add(UC_HOOK_MEM_READ, read)
    for i in range(case['iterations']):
        for n, value in enumerate(case['regs']):
            cpu.reg_write(UC_ARM_REG_R0 + n, value + i * case['strides'][n])
        cpu.reg_write(UC_ARM_REG_LR, 0x1000)
        cpu.emu_start(LINK + case['entry'], 0, count=2000000)
        assert cpu.reg_read(UC_ARM_REG_PC) == 0x1000, case['id']
    for address, expected in case['checks']:
        assert bytes(cpu.mem_read(address, len(expected))) == expected, case['id']
    return used


def stretches(used, code):
    """the used bytes as (offset, bytes) pieces of whole words; near neighbours joined"""
    words = sorted({o & ~3 for o in used})
    out = []
    for w in words:
        if out and w - out[-1][1] <= 32:
            out[-1][1] = w + 4
        else:
            out.append([w, w + 4])
    return [(lo, bytes(code[lo:hi])) for lo, hi in out]


class Table:
    def __init__(self):
        self.lines = ['/* Written by mkcases.py: do not edit. */', '#include "cases.h"', '']
        self.blobs = {}
        self.n = 0

    def name(self, prefix):
        self.n += 1
        return f'{prefix}{self.n}'

    def bytes(self, raw):
        key = bytes(raw)
        if key not in self.blobs:
            name = self.name('b')
            rows = [', '.join(str(v) for v in key[i:i + 32]) for i in range(0, len(key), 32)]
            self.lines.append(f'static const u8 {name}[{len(key)}] = {{\n' + ',\n'.join(rows) + '\n};')
            self.blobs[key] = name
        return self.blobs[key]

    def array(self, ctype, prefix, values, fmt='{:#x}'):
        if not values:
            return '0'
        name = self.name(prefix)
        self.lines.append(f'static const {ctype} {name}[] = {{ ' + ', '.join(fmt.format(v) for v in values) + ' };')
        return name


def addresses(raw, ranges):
    """offsets of the words of a small blob that are addresses of the bench's memory map"""
    if len(raw) > SMALL:
        return []
    return [o for o in range(0, len(raw) - 3, 4)
            if any(lo <= struct.unpack_from('<I', raw, o)[0] < hi for lo, hi in ranges)]


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--rom', type=Path, required=True)
    ap.add_argument('--spmark-dir', type=Path, required=True)
    ap.add_argument('--fixtures', type=Path, required=True)
    ap.add_argument('-o', type=Path, required=True)
    a = ap.parse_args()

    rom = a.rom.read_bytes()
    if hashlib.sha256(rom).hexdigest() != workloads.ROM_SHA:
        sys.exit('the ROM is not the decoded NEM-4 factory core.bin the bench is made for')
    files = rom_files(rom)
    dlls = [(name, *files[name.lower()]) for name in DLLS]
    msv = dlls[DLLS.index('MediaServerVideo.dll')]
    rom_ranges = [(msv[1], msv[1] + msv[2])]

    t = Table()
    images, cases = [], []      # images: dict(name, pieces, relocs, imports, shims)

    def image(name):
        for i, im in enumerate(images):
            if im['name'] == name:
                return i, im
        images.append(dict(name=name, pieces={}, relocs=set(), imports=[], shims=[]))
        return len(images) - 1, images[-1]

    def blobs(prefix, items, changed=()):
        rows = []
        for address, raw in items:
            assert address % 4 == 0 and len(raw) % 4 == 0 and RAM <= address and address + len(raw) <= RAM + RAM_SIZE
            rel = addresses(raw, [(RAM, RAM + RAM_SIZE), (LINK, LINK + LINK_SPAN)] + rom_ranges)
            for o in rel:
                notes.append(f'{prefix} {address:#x}+{o:#x}: {struct.unpack_from("<I", raw, o)[0]:#x}')
            again = int(address in changed)
            if prefix.startswith('w') and len(set(raw)) == 1 and not rel:
                rows.append(f'{{ {address:#x}, {len(raw)}, 0, {raw[0]:#x}, 0, 0, {again} }}')
            elif prefix.startswith('c') and len(raw) > SMALL:
                rows.append(f'{{ {address:#x}, {len(raw)}, 0, {zlib.crc32(raw):#x}, 0, 0, 0 }}')
            else:
                rows.append(f'{{ {address:#x}, {len(raw)}, {t.bytes(raw)}, 0, '
                            f'{t.array("u16", "r", rel)}, {len(rel)}, {again} }}')
        name = t.name(prefix)
        t.lines.append(f'static const struct blob {name}[] = {{\n\t' + ',\n\t'.join(rows) + '\n};')
        return name, len(rows)

    def add(name, kind, image_index, entry, case, regs, strides=(0, 0, 0), shim=0, dll=0, guard=b'', again=False):
        changed = set()
        if again:       # the writes that the checks do not find as they were
            same = {address for address, raw in case['writes'] if (address, raw) in case['checks']}
            changed = {address for address, raw in case['writes']} - same
        w, nw = blobs('w', case['writes'], changed)
        c, nc = blobs('c', case['checks'])
        g = t.bytes(guard) if guard else '0'
        cases.append(
            f'{{ "{name}", {kind}, {image_index}, {dll}, {nw}, {nc}, {len(guard)}, {entry:#x}, {shim:#x}, '
            f'{case.get("iterations", 1)}, {case["operations"]},\n\t  {{ ' + ', '.join(f'{v & 0xffffffff:#x}' for v in regs)
            + ' }, { ' + ', '.join(str(s) for s in strides) + f' }}, {w}, {c}, {g} }}')

    def loop_regs(given, sp):
        regs = [0x12340000 + n for n in range(13)] + [sp, 0x1234000e, 0]
        for r, value in given.items():
            regs[r] = value
        return regs

    notes = []

    # SPMark04 and its GLES library: functions, called with up to three arguments
    euser = rom[0x300000:0x400000]
    for case in workloads.cases(on_device=True):
        module = case['module']
        raw = (a.spmark_dir / module).read_bytes()
        code = workloads.image(a.spmark_dir / module)
        index, im = image(module)
        if module == 'libGLES_CM.dll':
            slot, dll, ordinal = GLES_DIVIDE
            target = struct.unpack_from('<I', rom, files[dll.lower()][0] - ROM + 0x40)[0]   # the export directory
            target = struct.unpack_from('<I', rom, target - ROM + 4 * (ordinal - 1))[0]
            assert struct.unpack_from('<I', code, slot)[0] == ordinal and target == 0x503a2f6c
            if not im['imports']:
                im['imports'].append((slot, DLLS.index(dll), ordinal))
            traced = bytearray(code)
            struct.pack_into('<I', traced, slot, target)
        else:
            traced = code
        for lo, piece in stretches(trace(case, traced, euser), code):
            im['pieces'][lo] = max(im['pieces'].get(lo, b''), piece, key=len)
        im['all_relocs'] = e32_relocs(raw)
        regs = list(case['regs']) + [0] * (16 - len(case['regs']))
        strides = list(case['strides']) + [0] * (3 - len(case['strides']))
        add(case['id'], 'K_FUNCTION', index, case['entry'], case, regs, strides)

    # Super Monkey Ball: one loop, entered with three registers and a stack frame
    code = monkey.extract(a.fixtures / 'super_monkey_ball/local/SuperMonkeyBall.app')
    index, im = image('SuperMonkeyBall.app')
    im['pieces'][monkey.ENTRY] = code
    im['shims'].append(monkey.EXIT)
    im['all_relocs'] = set()
    for pattern in ('forward', 'reverse'):
        f = monkey.fixture(pattern)
        case = dict(operations=monkey.PIXELS,
                    writes=[(monkey.SOURCE, f['source']), (monkey.ARENA, f['initial']), (monkey.STACK, f['stack'])],
                    checks=[(monkey.ARENA, f['expected']), (monkey.SOURCE, f['source']), (monkey.STACK, f['stack'])])
        add('monkey-' + pattern, 'K_LOOP', index, monkey.ENTRY, case,
            loop_regs({4: monkey.FIRST, 5: f['coordinate'], 7: monkey.DEST}, monkey.STACK), shim=monkey.EXIT)

    # Sega Rally and Asphalt Urban GT: loops cut out of their functions
    codes = {}
    for name, (title, entry, last) in game.LOOPS.items():
        if title not in codes:
            codes[title] = game.image(title, a.fixtures)
        index, im = image(game.IMAGES[title][0].rsplit('/', 1)[1])
        im['pieces'][entry] = codes[title][entry:last + 4]
        im['shims'].append(last + 4)
        im.setdefault('all_relocs', e32_relocs((a.fixtures / game.IMAGES[title][0]).read_bytes()))
        case = game.fixture(name)
        add(name, 'K_LOOP', index, entry, case, loop_regs(case['regs'], game.STACK), shim=last + 4)

    # Sega Rally's full-screen loop, which calls two functions of the ROM's FbsCli.dll
    case, code = sega_scan.fixture(rom, a.fixtures)
    index, im = image('6R12.app')
    im['pieces'][sega_scan.ENTRY] = code[sega_scan.ENTRY:sega_scan.LAST + 4]
    im['pieces'][0x35018] = code[0x35018:0x35038]       # the two import stubs, as sega_scan.payload keeps them
    im['shims'].append(sega_scan.LAST + 4)
    for slot, (ordinal, target) in sega_scan.IMPORTS.items():
        im['pieces'][slot] = code[slot:slot + 4]
        im['imports'].append((slot, DLLS.index('FbsCli.dll'), ordinal))
    add(case['id'], 'K_LOOP', index, sega_scan.ENTRY, case, loop_regs(case['regs'], case['stack']),
        shim=sega_scan.LAST + 4)

    # the JPEG decoder's error diffusion: Thumb code of the ROM's MediaServerVideo.dll
    case = jpeg_workload.make(a.spmark_dir / 'TEST.JPG')
    entry = jpeg_workload.BASE + case['entry']
    assert msv[1] <= entry < msv[1] + msv[2]
    guard = rom[(entry & ~1) - ROM:(entry & ~1) - ROM + 16]
    add(case['id'], 'K_FUNCTION', -1, entry - msv[1], case, list(case['regs']) + [0] * 14,
        dll=DLLS.index('MediaServerVideo.dll'), guard=guard, again=True)

    # the code chunk: every image's pages one after the other, behind a page for bench.c's own stubs
    at = PAGE
    rows = []
    for im in images:
        pieces = sorted(im['pieces'].items())
        spans = [(lo, lo + len(raw)) for lo, raw in pieces] + [(s, s + SHIM) for s in im['shims']]
        spans.sort()
        assert all(a1 <= b0 for (a0, a1), (b0, b1) in zip(spans, spans[1:])), f'{im["name"]}: pieces overlap'
        lo, hi = spans[0][0] & -PAGE, (spans[-1][1] + PAGE - 1) & -PAGE
        covered = {o for start, raw in pieces for o in range(start, start + len(raw), 4)}
        relocs = sorted(im['all_relocs'] & covered)
        for o in relocs:        # what such a word points at must be in the table too
            value = struct.unpack_from('<I', dict(pieces)[max(s for s, _ in pieces if s <= o)],
                                       o - max(s for s, _ in pieces if s <= o))[0]
            assert value - LINK in covered, f'{im["name"]}+{o:#x} points outside the pieces ({value:#x})'
            notes.append(f'{im["name"]} reloc {o:#x}: {value:#x}')
        for slot, dll, ordinal in im['imports']:
            assert slot in covered
            notes.append(f'{im["name"]} import {slot:#x}: {DLLS[dll]} ordinal {ordinal}')
        p = t.name('p')
        t.lines.append(f'static const struct piece {p}[] = {{\n\t'
                       + ',\n\t'.join(f'{{ {o:#x}, {len(raw)}, {t.bytes(raw)} }}' for o, raw in pieces) + '\n};')
        r = t.array('u32', 'l', relocs)
        if im['imports']:
            m = t.name('i')
            t.lines.append(f'static const struct import {m}[] = {{ '
                           + ', '.join(f'{{ {s:#x}, {d}, {o} }}' for s, d, o in im['imports']) + ' };')
        else:
            m = '0'
        rows.append(f'{{ {lo:#x}, {hi - lo:#x}, {at:#x}, {p}, {r}, {m}, {len(pieces)}, {len(relocs)}, {len(im["imports"])} }}'
                    f'\t/* {im["name"]}: {sum(len(raw) for _, raw in pieces)} bytes of it */')
        at += hi - lo
    t.lines += ['', 'const struct image images[] = {\n\t' + ',\n\t'.join(rows) + '\n};',
                'const struct romdll romdlls[] = {\n\t'
                + ',\n\t'.join(f'{{ "{name}", {base:#x}, {size:#x} }}' for name, base, size in dlls) + '\n};',
                'const struct kcase cases[] = {\n\t' + ',\n\t'.join(cases) + '\n};',
                f'const u32 nimages = {len(images)}, nromdlls = {len(dlls)}, ncases = {len(cases)}, '
                f'code_chunk_size = {at:#x};', '']
    a.o.write_text('\n'.join(t.lines))
    print(f'{a.o}: {len(cases)} kernels, {len(images)} programs, code chunk {at // 1024} KB')
    for note in notes:
        print('  address:', note)


if __name__ == '__main__':
    main()
