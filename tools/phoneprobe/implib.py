#!/usr/bin/env python3
"""Name -> ordinal table of a Symbian 6.1 import library (dlltool's ar of ARM COFF objects).

usage: implib.py LIB [substring ...]
"""
import struct
import sys


def members(path):
    d = open(path, 'rb').read()
    assert d[:8] == b'!<arch>\n'
    pos = 8
    longnames = b''
    while pos + 60 <= len(d):
        h = d[pos:pos + 60]
        name = h[:16].decode().rstrip()
        size = int(h[48:58])
        body = d[pos + 60:pos + 60 + size]
        pos += 60 + size + (size & 1)
        if name == '//':
            longnames = body
            continue
        if name.startswith('/') and name[1:].isdigit():
            o = int(name[1:])
            name = longnames[o:longnames.index(b'\n', o)].decode()
        yield name.rstrip('/'), body


def coff_symbols(obj):
    """(name, value, section number, storage class) of a COFF object, plus its sections."""
    _, nsec, _, symoff, nsym, opt, _ = struct.unpack_from('<HHIIIHH', obj, 0)
    secs = []
    for i in range(nsec):
        s = 20 + opt + 40 * i
        nm = obj[s:s + 8].rstrip(b'\0').decode()
        size, raw = struct.unpack_from('<II', obj, s + 16)
        secs.append((nm, obj[raw:raw + size] if raw else b''))
    strtab = symoff + 18 * nsym
    syms = []
    i = 0
    while i < nsym:
        e = obj[symoff + 18 * i:symoff + 18 * i + 18]
        if e[:4] == b'\0\0\0\0':
            o = struct.unpack_from('<I', e, 4)[0]
            nm = obj[strtab + o:obj.index(b'\0', strtab + o)].decode()
        else:
            nm = e[:8].rstrip(b'\0').decode()
        value, sec, _, cls, naux = struct.unpack_from('<IhHBB', e, 8)
        syms.append((nm, value, sec, cls))
        i += 1 + naux
    return syms, secs


def table(path):
    """{name: ordinal} and the DLL name the library names."""
    out = {}
    dll = None
    for name, body in members(path):
        if not name.endswith('.o') or name in ('', '/'):
            continue
        try:
            syms, secs = coff_symbols(body)
        except Exception:
            continue
        if name.startswith('ds'):
            ordinal = None
            for nm, data in secs:
                if nm in ('.idata$5', '.idata$4') and len(data) >= 4:
                    ordinal = struct.unpack_from('<I', data)[0] & 0x7fffffff
            for nm, value, sec, cls in syms:
                if cls == 2 and sec > 0 and not nm.startswith('__imp_') and not nm.startswith('.'):
                    out[nm] = ordinal
        else:
            for nm, data in secs:
                if nm == '.idata$7' and data.strip(b'\0'):
                    dll = data.rstrip(b'\0').decode(errors='replace')
    return out, dll


if __name__ == '__main__':
    t, dll = table(sys.argv[1])
    print('#', dll, len(t), 'names')
    for nm, o in sorted(t.items(), key=lambda kv: kv[1] or 0):
        if len(sys.argv) < 3 or any(s.lower() in nm.lower() for s in sys.argv[2:]):
            print(o, nm)
