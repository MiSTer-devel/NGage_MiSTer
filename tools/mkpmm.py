#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The phone's permanent memory (PMM) before its first start.

NOS keeps PMM in the top 64 KiB of CS0. The QD uses eight 8 KiB sectors
at 0xFF0000. The original N-Gage uses four 16 KiB sectors at 0x7F0000.
Both start with the same first catalogue. Leave the rest erased so NOS
creates the other sectors at its own spacing. The second catalogue starts
two sectors from the end (0xC000 for the QD, 0x8000 for the original).

Group 212, record 3 is the two-byte AUX startup reason. EStart asks for
it through HelperDrv ("auxstart") at every boot. The fresh PMM requests
105 to format the blank C: once. The firmware writes 100 at first boot.
Use tools/mkphone.py to make both files together.

Group 50 is there because of an order the firmware does not keep by itself.
At the first start Startup.app asks NOS for record 1 of group 50 and waits
for the answer; on "no such record" it never goes on, and the phone stays
at the Nokia logo. NOS writes the group's two records, from the defaults in
its own tables (00 02 00 00 and 04 00 00 00, at 0x516F6A9C in RH-29 4.10),
when its network server starts, and nothing makes that come first. On the
core it does (the first start was run at both cache sizes); in the
reference model, whose processor and memory are quicker, Startup.app asks
first. A phone from the factory has the records. With them in the image
the first start does not depend on which comes first.

The record also erases a C: that is in use: EStart asks at every start and
formats on 105 whatever C: holds. To go on with an existing C: under a new
PMM, start from an erased one (--erased, every byte FF): NOS fills it in,
without the record, and C: stays as it is.

The layout was read from what RH-29 4.10's NOS wrote to an erased PMM on the
core (2026-11-26); it is not from Nokia documentation:

  a sector in use     F0 F0 F8 FF 02 00 "PMMCAT" 01 00 00 00, a 32-bit word
                      (0 in the first catalogue, 0x00020000 in the second),
                      FF FF FF FF 02 00, then records from offset 0x20
  a free sector       F0 F0 FE, and 01 00 00 00 at offset 0x0C
  a record            F4, group, record (16 bits), 55 FF FF FF, length (16
                      bits), the offset of the next record in the sector (16
                      bits), then the data. Numbers are little-endian. When
                      a record is written again the old one's first byte is
                      programmed down to A4.

  mkpmm.py OUT            write the PMM for a new blank C: (65536 bytes)
  mkpmm.py --erased OUT   write an erased PMM, for a C: that is to be kept
  mkpmm.py --check FILE   FILE is exactly the image this tool writes
  mkpmm.py --list FILE    the records in use in a PMM image
  Add --original to list records from a used 4.03 PMM.
"""
import argparse
import struct
import sys
from pathlib import Path

SIZE = 64 * 1024
RECORDS_AT = 0x20
AUX_GROUP, AUX_RECORD = 212, 3
AUX_FORMAT = 105
# Both models wrote these defaults on first start (RH-29 4.10 table at 0x516F6A9C).
NET_GROUP, NET_DEFAULTS = 50, (bytes.fromhex("00020000"), bytes.fromhex("04000000"))


def record(at, group, number, data):
    return (bytes([0xF4, group]) + struct.pack("<H", number) + b"\x55\xFF\xFF\xFF"
            + struct.pack("<HH", len(data), at + 12 + len(data)) + data)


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
    mode.add_argument("--erased", action="store_true", help="write an empty PMM")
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
