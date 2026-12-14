#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Create a C: drive and settings in a new directory, or specify
both paths for QEMU. Use "none" to disable either path in QEMU.
Use --qd for the QD drive with FixQD. The default blank pair lets the
firmware format C: on first boot.
"""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "web"))
from drives import images


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path, help="output directory or C: path")
    parser.add_argument("pmm", type=Path, nargs="?", help="settings path when specifying C: explicitly")
    parser.add_argument("--qd", action="store_true", help="create the QD drive with FixQD and matching settings")
    args = parser.parse_args()
    if args.pmm is None:
        c, pm = args.path / "boot0.vhd", args.path / "boot1.vhd"
    else:
        c, pm = args.path, args.pmm
    if c == pm or any(p.exists() or p.is_symlink() for p in (c, pm) if str(p) != "none"):
        parser.error("use two new files together to avoid erasing saves")
    pair = images(original=not args.qd)
    for path, data in ((c, pair["boot0.vhd"]), (pm, pair["boot1.vhd"])):
        if str(path) != "none":
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("xb") as out:
                out.write(data)


if __name__ == "__main__":
    main()
