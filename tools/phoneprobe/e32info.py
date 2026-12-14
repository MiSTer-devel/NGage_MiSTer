#!/usr/bin/env python3
"""Print the layout of a Symbian OS 6.1 program file (E32Image, EKA1 format).

usage: e32info.py FILE [-v]
"""
import struct
import sys

FIELDS = ('uid1 uid2 uid3 check sig cpu sumcode sumdata version time_lo time_hi flags codesize '
          'datasize heapmin heapmax stack bss entry codebase database ndll expoff expcount textsize '
          'codeoff dataoff impoff creloff dreloff priority').split()


def crc16(data, crc=0):
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x1021 if crc & 0x8000 else crc << 1) & 0xffff
    return crc


def uid_check(uids):
    b = struct.pack('<3I', *uids)
    return (crc16(b[1::2]) << 16) | crc16(b[0::2])


def wordsum(b):
    b = b + b'\0' * (-len(b) % 4)
    return sum(struct.unpack('<%dI' % (len(b) // 4), b)) & 0xffffffff


def parse(d):
    h = dict(zip(FIELDS, struct.unpack_from('<31I', d, 0)))
    h['imports'] = []
    if h['impoff']:
        o = h['impoff']
        size = struct.unpack_from('<I', d, o)[0]
        p = o + 4
        for _ in range(h['ndll']):
            nameoff, n = struct.unpack_from('<II', d, p)
            name = d[o + nameoff:d.index(b'\0', o + nameoff)].decode()
            h['imports'].append((name, list(struct.unpack_from('<%dI' % n, d, p + 8))))
            p += 8 + 4 * n
        h['impsize'] = size
    for key in ('creloff', 'dreloff'):
        rel = []
        o = h[key]
        if o:
            size, n = struct.unpack_from('<II', d, o)
            p = o + 8
            end = p + size
            while p < end:
                page, bsize = struct.unpack_from('<II', d, p)
                if bsize == 0:
                    break
                for e in struct.unpack_from('<%dH' % ((bsize - 8) // 2), d, p + 8):
                    if e >> 12:
                        rel.append((page + (e & 0xfff), e >> 12))
                p += bsize
            h[key + '_n'] = n
            h[key + '_size'] = size
        h[key + '_list'] = rel
    return h


def main():
    d = open(sys.argv[1], 'rb').read()
    h = parse(d)
    for k in FIELDS:
        print(f'{k:10s} {h[k]:#010x}')
    print('file size', hex(len(d)))
    print('uid check', hex(uid_check((h['uid1'], h['uid2'], h['uid3']))), 'stored', hex(h['check']))
    code = d[h['codeoff']:h['codeoff'] + h['codesize']]
    print('code sum (whole code section)', hex(wordsum(code)), ' text only', hex(wordsum(code[:h['textsize']])), ' stored', hex(h['sumcode']))
    if h['dataoff']:
        print('data sum', hex(wordsum(d[h['dataoff']:h['dataoff'] + h['datasize']])), 'stored', hex(h['sumdata']))
    for name, imps in h['imports']:
        print(f'import {name}: {len(imps)}', imps[:12] if '-v' in sys.argv else '')
    print('import section size', h.get('impsize'))
    for key in ('creloff', 'dreloff'):
        rel = h[key + '_list']
        if h[key]:
            import collections
            print(key, 'count', h[key + '_n'], 'size', h[key + '_size'], 'types', dict(collections.Counter(t for _, t in rel)), 'first', [hex(a) for a, _ in rel[:6]])
    if h['expcount']:
        print('exports', [hex(x) for x in struct.unpack_from('<%dI' % min(h['expcount'], 8), d, h['expoff'])])
    if '-v' in sys.argv:
        ts = h['textsize']
        iat = []
        p = ts
        while p + 4 <= len(code):
            w = struct.unpack_from('<I', code, p)[0]
            if w == 0 and len(iat) >= sum(len(i) for _, i in h['imports']):
                break
            iat.append(w)
            p += 4
        print('words at textsize (IAT):', [hex(x) for x in iat[:24]])
        print('entry bytes:', code[h['entry']:h['entry'] + 32].hex())


if __name__ == '__main__':
    main()
