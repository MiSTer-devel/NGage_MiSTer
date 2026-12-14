#!/usr/bin/env python3
"""Unpack an N-Gage .blz game package ("NGPK"), as BLZinstapp does on the phone.

usage: unblz.py PACKAGE.blz OUTDIR      (OUTDIR gets the card's tree: System/Apps/...)
       unblz.py -l PACKAGE.blz          (list only)

Layout, worked out from BLZinstapp 0.50 (blzinstapp.app):
  0   "NGPK"
  4   version, 0x100
  8   A  packed size of the files
  12  B  size of the files unpacked
  16  C  packed size of the directory
  20  D  size of the directory unpacked
  24  a 16-bit check value (not used here)
  28  the files: one zlib stream, cut into pieces of 0xA000 bytes that are
      stored LAST PIECE FIRST: the installer reads the piece at the end of the
      file, shortens the file by it and goes on, so that unpacking on the card
      needs little room beyond the game itself. The first piece of the stream
      is therefore the last 0xA000 bytes, and the piece at offset 28 (the
      remainder, A mod 0xA000 bytes) is the stream's end.
  28+A the directory, one zlib stream of C bytes: entries of a length byte, a
      name and a 32-bit size; size 0xFFFFFFFF opens a folder, a length byte of
      0 closes one. The files' contents follow each other in this order.
The package is read as data; nothing in it is run.
"""
import os
import struct
import sys
import zlib

PIECE = 0xA000


def read(path):
    d = open(path, 'rb').read()
    magic, ver, a, b, c, dd, _ = struct.unpack_from('<4sIIIIII', d, 0)
    if magic != b'NGPK' or ver != 0x100 or 28 + a + c != len(d):
        raise SystemExit(f'{path}: not an NGPK 1.00 package')
    directory = zlib.decompress(d[28 + a:])
    assert len(directory) == dd
    payload = d[28:28 + a]
    pieces = []
    end = a
    while end > 0:
        start = max(0, end - PIECE)
        pieces.append(payload[start:end])
        end = start
    data = zlib.decompress(b''.join(pieces))
    assert len(data) == b, (len(data), b)
    files = []
    stack = []
    p = pos = 0
    while p < len(directory):
        n = directory[p]
        p += 1
        if n == 0:
            if not stack:
                break
            stack.pop()
            continue
        name = directory[p:p + n].decode('latin-1')
        size, = struct.unpack_from('<I', directory, p + n)
        p += n + 4
        if '/' in name or '\\' in name or name in ('.', '..'):
            raise SystemExit(f'{path}: unsafe name {name!r}')
        if size == 0xFFFFFFFF:
            stack.append(name)
        else:
            files.append(('/'.join(stack + [name]), data[pos:pos + size]))
            pos += size
    assert pos == len(data), (pos, len(data))
    return files


def main():
    if sys.argv[1] == '-l':
        for name, body in read(sys.argv[2]):
            print(f'{len(body):9d}  {name}')
        return
    files = read(sys.argv[1])
    out = sys.argv[2]
    for name, body in files:
        dest = os.path.join(out, *name.split('/'))
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        with open(dest, 'wb') as f:
            f.write(body)
    print(f'{sys.argv[1]}: {len(files)} files, {sum(len(b) for _, b in files)} bytes')


if __name__ == '__main__':
    main()
