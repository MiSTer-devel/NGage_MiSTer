#!/usr/bin/env python3
"""Make a Symbian OS 6.1 program file (E32Image, the EKA1 format) from a linked ELF.

usage: mke32.py IN.elf OUT.app UID3

The ELF is linked with link.ld and --emit-relocs: one code section at
0x10000000 (.text, import address table, constants, export directory), no
data. The layout written is the one of the programs on a game card
(docs: research/symbian/ROM-FORMAT.md section 6; e32info.py prints it).
"""
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from e32info import uid_check, wordsum  # noqa: E402

DLLS = (('euser', 'EUSER[100039e5].DLL'), ('efsrv', 'EFSRV[100039e4].DLL'), ('hal', 'HAL[100039e8].DLL'))
R_ARM_ABS32, R_ARM_TARGET1 = 2, 38
# relocations that are relative or markers: nothing for the loader to do
RELATIVE = {0, 1, 3, 4, 10, 28, 29, 30, 40, 42, 102, 103}


class Elf:
    def __init__(self, d):
        self.d = d
        assert d[:6] == b'\x7fELF\x01\x01', 'not a 32-bit little-endian ELF'
        shoff, = struct.unpack_from('<I', d, 0x20)
        shentsize, shnum, shstrndx = struct.unpack_from('<HHH', d, 0x2e)
        self.sections = []
        for i in range(shnum):
            name, typ, flags, addr, off, size, link, info, align, entsize = struct.unpack_from('<10I', d, shoff + i * shentsize)
            self.sections.append(dict(name=name, type=typ, flags=flags, addr=addr, off=off, size=size, link=link, info=info, entsize=entsize))
        strtab = self.sections[shstrndx]
        for s in self.sections:
            s['name'] = self.cstr(strtab['off'] + s['name'])
        self.symbols = {}
        for s in self.sections:
            if s['type'] == 2:  # SHT_SYMTAB
                names = self.sections[s['link']]['off']
                for i in range(s['size'] // 16):
                    name, value, size, info, other, shndx = struct.unpack_from('<IIIBBH', d, s['off'] + 16 * i)
                    self.symbols[self.cstr(names + name)] = value

    def cstr(self, off):
        return self.d[off:self.d.index(b'\0', off)].decode()

    def relocs(self):
        for s in self.sections:
            if s['type'] == 9:  # SHT_REL
                target = self.sections[s['info']]
                if not target['flags'] & 2:  # not loaded (debug information)
                    continue
                for i in range(s['size'] // 8):
                    off, info = struct.unpack_from('<II', self.d, s['off'] + 8 * i)
                    yield off, info & 0xff, target['name']
            elif s['type'] == 4 and self.sections[s['info']]['flags'] & 2:
                raise SystemExit('RELA relocations: not expected for ARM')


def main():
    src, dst, uid3 = sys.argv[1], sys.argv[2], int(sys.argv[3], 0)
    elf = Elf(open(src, 'rb').read())
    sym = elf.symbols
    base, text_end, code_end = sym['__code_start'], sym['__text_end'], sym['__code_end']
    assert sym['__image_end'] == code_end, 'the image has .data or .bss'
    veneers = [n for n in sym if n.endswith('_veneer') or '_from_arm' in n or '_from_thumb' in n]
    assert not veneers, f'the linker made interworking veneers: {veneers}'

    code = bytearray(code_end - base)
    for s in elf.sections:
        if s['flags'] & 2 and s['type'] == 1 and s['size']:  # allocated PROGBITS
            assert base <= s['addr'] and s['addr'] + s['size'] <= code_end, s['name']
            code[s['addr'] - base:s['addr'] - base + s['size']] = elf.d[s['off']:s['off'] + s['size']]
    assert len(code) % 4 == 0

    # the import address table: ordinals, a DLL after the other, then a zero
    blocks = []
    at = text_end
    for key, dllname in DLLS:
        lo, hi = sym[f'__iat_{key}'], sym[f'__iat_{key}_end']
        assert lo == at, 'import table out of order'
        ordinals = list(struct.unpack_from('<%dI' % ((hi - lo) // 4), code, lo - base))
        assert all(0 < o < 0x10000 for o in ordinals)
        if ordinals:
            blocks.append((dllname, ordinals))
        at = hi
    assert struct.unpack_from('<I', code, at - base)[0] == 0

    relocs = set()
    for off, typ, secname in elf.relocs():
        if typ in (R_ARM_ABS32, R_ARM_TARGET1):
            assert base <= off < code_end and off % 4 == 0, (hex(off), secname)
            value, = struct.unpack_from('<I', code, off - base)
            assert base <= value <= code_end, f'{secname}+{off - base:#x}: {value:#x} is not an address in the image'
            relocs.add(off - base)
        elif typ not in RELATIVE:
            raise SystemExit(f'relocation type {typ} in {secname} at {off:#x}: not handled')

    # import section: size, a block per DLL (name offset, count, ordinals), the names
    head = 4 + sum(8 + 4 * len(o) for _, o in blocks)
    names = b''
    imp = b''
    for dllname, ordinals in blocks:
        imp += struct.pack('<II', head + len(names), len(ordinals)) + struct.pack('<%dI' % len(ordinals), *ordinals)
        names += dllname.encode() + b'\0'
    names += b'\0' * (-len(names) % 4)
    imp = struct.pack('<I', head + len(names)) + imp + names

    # code relocations: a block per 4 KB page, entries (type 3 << 12) | offset
    body = b''
    pages = {}
    for r in sorted(relocs):
        pages.setdefault(r & ~0xfff, []).append(r & 0xfff)
    for page in sorted(pages):
        ents = [0x3000 | o for o in pages[page]]
        if len(ents) & 1:
            ents.append(0)
        body += struct.pack('<II', page, 8 + 2 * len(ents)) + struct.pack('<%dH' % len(ents), *ents)
    rel = struct.pack('<II', len(body), len(relocs)) + body if relocs else b''

    code_off = 0x7c
    imp_off = code_off + len(code)
    rel_off = imp_off + len(imp) if rel else 0
    uids = (0x10000079, 0x100039ce, uid3)  # a DLL, an application, this one
    header = struct.pack(
        '<31I',
        *uids, uid_check(uids), 0x434f5045, 0x2000,
        wordsum(bytes(code)), 0,
        0x00af0001,                      # tools version 1.00(175), as the SDK's
        0x09b93b40, 0x00e0e375,          # a fixed build time
        3,                               # a DLL whose entry point is not called
        len(code), 0,
        0x1000, 0x100000, 0x2000, 0,     # heap, stack, .bss
        sym['_E32Dll'] - base, base, 0,
        len(blocks),
        code_off + sym['__export_dir'] - base, 1,
        text_end - base,
        code_off, 0, imp_off, rel_off, 0,
        350)                             # EPriorityForeground
    assert len(header) == 0x7c
    open(dst, 'wb').write(header + bytes(code) + imp + rel)
    print(f'{dst}: {0x7c + len(code) + len(imp) + len(rel)} bytes, code {len(code)}, text {text_end - base}, '
          f'{sum(len(o) for _, o in blocks)} imports from {len(blocks)} DLLs, {len(relocs)} relocations')


if __name__ == '__main__':
    main()
