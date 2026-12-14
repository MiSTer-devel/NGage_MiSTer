#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Create or inspect a 64 KiB N-Gage settings file (PMM). Use mkphone.py
to create both startup files. A fresh PMM contains format request 105
in group 212, record 3. EStart checks it on every boot and will erase
even a valid C: drive. The firmware writes 100 after formatting.
"""
import argparse
import struct
import sys
from pathlib import Path

SIZE = 64 * 1024
RECORDS_AT = 0x20
AUX_GROUP, AUX_RECORD = 212, 3
AUX_FORMAT = 105
# Startup.app can request group 50 before the NOS network server creates
# it. Seed both records from RH-29 4.10 at 0x516F6A9C to avoid a boot hang.
NET_GROUP, NET_DEFAULTS = 50, (bytes.fromhex("00020000"), bytes.fromhex("04000000"))


def record(at, group, number, data):
    return (bytes([0xF4, group]) + struct.pack("<H", number) + b"\x55\xFF\xFF\xFF"
            + struct.pack("<HH", len(data), at + 12 + len(data)) + data)


# Both models share the first catalogue. NOS formats the remaining space
# in 8 KiB sectors on the QD and 16 KiB sectors on the original N-Gage.
def image():
    img = bytearray(b"\xFF" * SIZE)
    header = b"\xF0\xF0\xF8\xFF\x02\x00PMMCAT" + struct.pack("<IIIH", 1, 0, 0xffffffff, 2)
    img[:len(header)] = header
    at = RECORDS_AT
    for group, number, data in [(AUX_GROUP, AUX_RECORD, struct.pack("<H", AUX_FORMAT))] + [
            (NET_GROUP, n, d) for n, d in enumerate(NET_DEFAULTS)]:
        rec = record(at, group, number, data)
        img[at:at + len(rec)] = rec
        at += len(rec)
    return bytes(img)


def records(img, *, nem4=False):
    """(sector, offset, group, number, data) of every record in use, in flash order."""
    size = 0x4000 if nem4 else 0x2000
    for s in range(0, len(img), size):
        sec = img[s:s + size]
        if sec[6:12] != b"PMMCAT":
            continue
        at = RECORDS_AT
        while at + 12 <= len(sec) and sec[at] != 0xFF:
            number, = struct.unpack_from("<H", sec, at + 2)
            length, nxt = struct.unpack_from("<HH", sec, at + 8)
            if sec[at] == 0xF4:
                yield s, at, sec[at + 1], number, sec[at + 12:at + 12 + length]
            if nxt <= at:
                break
            at = nxt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    parser.add_argument("--original", action="store_true", help="list NEM-4 4.03 records in 16 KiB sectors")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--list", action="store_true", help="show records in use")
    mode.add_argument("--check", action="store_true", help="check a generated PMM")
    mode.add_argument("--erased", action="store_true", help="write 64 KiB of 0xFF without a format request")
    args = parser.parse_args()
    if args.list:
        img = args.path.read_bytes()
        if len(img) != SIZE:
            sys.exit(f"mkpmm: a PMM image is {SIZE} bytes")
        entries = records(img, nem4=args.original)
        for s, at, group, number, data in sorted(entries, key=lambda r: (r[2], r[3], r[0], r[1])):
            print(f"group {group:3d} record {number:3d}  {len(data):2d} bytes at 0x{s + at:04X}  {data.hex()}")
        return
    img = b"\xFF" * SIZE if args.erased else image()
    if args.check:
        if args.path.read_bytes() != img:
            sys.exit(f"mkpmm: {args.path} differs from the generated PMM")
        return
    with args.path.open("xb") as out:
        out.write(img)


if __name__ == "__main__":
    main()
