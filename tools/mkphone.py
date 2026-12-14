#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Create the same blank C: and settings files as the firmware page.

Pass a new directory for MiSTer, or two explicit paths for the reference
model. The model uses "none" to disable either file. Never generate fresh
settings next to an existing drive. They ask the phone to format C:.
"""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mkpmm


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path, help="output directory or C: path")
    parser.add_argument("pmm", type=Path, nargs="?", help="settings path when specifying C: explicitly")
    args = parser.parse_args()
    if args.pmm is None:
        c, pm = args.path / "boot0.vhd", args.path / "boot1.vhd"
    else:
        c, pm = args.path, args.pmm
    targets = [(c, b"\xff" * (4 << 20)), (pm, mkpmm.image())]
    if c == pm or any(p.exists() or p.is_symlink() for p, _ in targets if str(p) != "none"):
        parser.error("use two new files together to avoid erasing saves")
    for path, data in targets:
        if str(path) != "none":
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("xb") as out:
                out.write(data)


if __name__ == "__main__":
    main()
