#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Check both release ZIPs and the CLI against the pairs tested on MiSTer."""
from hashlib import sha256
from pathlib import Path
from subprocess import run
from sys import executable
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from build import bundle_fixqd
from drives import MODULE, MODULE_SHA256

ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / "tools"
PAIRS = {
    "QD": ("044c4366e62ca0e83e65e2eae3426a0ee3fab5d7f9ea3423d6a7c2510563c63f",
           "8a836235a53a76a6e5428c41020d8133e4743b6a6b940f2fd413fcd9caabfbe7"),
    "original": ("cd3517473707d59c3d915b52a3e16213cadce80d9ffb2b4371958fb7acb51a08",
                 "714f1c62dea5e962b0017c1643cab6ef7ad753b50ac27ec1fda3a3fd1cbd8f6b"),
}


def check(root, model, expected):
    args = ["--qd"] if model == "QD" else []
    out = root / model
    create = [executable, "-I", TOOLS / "mkphone.py", *args, out]
    run(create, check=True)
    run([executable, "-I", TOOLS / "mkpmm.py", *args, "--check", out / "boot1.vhd"], check=True)
    release = "blank-drives.zip" if model == "QD" else "extras/blank-4.0.3-drives.zip"
    with ZipFile(ROOT / "releases" / release) as archive:
        assert sorted(archive.namelist()) == ["boot0.vhd", "boot1.vhd"]
        for i, digest in enumerate(expected):
            name = f"boot{i}.vhd"
            data = archive.read(name)
            assert data == (out / name).read_bytes()
            assert sha256(data).hexdigest() == digest, (model, name)
        c = archive.read("boot0.vhd")
        pm = archive.read("boot1.vhd")
        if model == "QD":
            assert "FixQD.mdl".encode("utf-16le") in c and pm[44:46] == bytes([100, 0])
        else:
            assert c == b"\xff" * (4 << 20) and pm[44:46] == bytes([105, 0])

    # If either file exists, creating its partner could erase the user's saves.
    for name in ("boot0.vhd", "boot1.vhd"):
        for path in out.iterdir():
            path.unlink()
        existing = out / name
        existing.write_bytes(b"existing")
        result = run(create, capture_output=True, text=True)
        assert result.returncode and "erasing saves" in result.stderr
        assert list(out.iterdir()) == [existing] and existing.read_bytes() == b"existing"
    print(f"{model}: verified ZIP, CLI, drive contents, settings and overwrite protection")


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    bundle_fixqd(root)
    for model, expected in PAIRS.items():
        check(root, model, expected)
    with ZipFile(root / "FixQD-0.666.zip") as source:
        assert sha256(source.read("System/Recogs/FixQD.mdl")).hexdigest() == MODULE_SHA256
        assert source.read("FixQD-source/COPYING") == (MODULE.parent / "COPYING").read_bytes()
        assert source.read("FixQD-source/fixqd/src/FixQD.cpp") == (MODULE.parent / "fixqd/src/FixQD.cpp").read_bytes()
