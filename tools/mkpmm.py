#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Create or inspect a 64 KiB N-Gage settings file (PMM). Use mkphone.py
to create both startup files. Group 212, record 3 must match the drive.
105 formats C: on first boot. 100 keeps an existing filesystem.
"""
import argparse
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "web"))
from drives import PMM_SIZE as SIZE, RECORDS_AT, settings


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
    model = parser.add_mutually_exclusive_group()
    model.add_argument("--qd", action="store_true", help="use the settings for the preformatted QD drive")
    model.add_argument("--original", action="store_true", help="list NEM-4 4.03 records in 16 KiB sectors")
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
    img = b"\xFF" * SIZE if args.erased else settings(original=not args.qd)
    if args.check:
        if args.path.read_bytes() != img:
            sys.exit(f"mkpmm: {args.path} differs from the generated PMM")
        return
    with args.path.open("xb") as out:
        out.write(img)


if __name__ == "__main__":
    main()
