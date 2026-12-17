#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Build the static site from web/ alone."""
from pathlib import Path
from shutil import copyfile, rmtree
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

HERE = Path(__file__).resolve().parent
PUBLIC = HERE / "public"


def bundle(path, files):
    with ZipFile(path, "w") as out:
        for name, data in files.items():
            item = ZipInfo(name, (2006, 1, 25, 0, 0, 0))
            item.external_attr = 0o100644 << 16
            out.writestr(item, data, compress_type=ZIP_DEFLATED)


def bundle_fixqd(dest):
    source = HERE / "fixqd"
    files = {"System/Recogs/FixQD.mdl": (source / "FixQD.mdl").read_bytes()}
    for name in ("COPYING", "README.md", "common/inc/CommonEngine.hpp", "common/inc/SharedData.hpp",
                 "common/inc/SysUtilEx.hpp", "fixqd/group/bld.inf", "fixqd/group/fixqd.mmp",
                 "fixqd/group/runme.cmd", "fixqd/inc/FixQD.hpp", "fixqd/src/FixQD.cpp"):
        files["FixQD-source/" + name] = (source / name).read_bytes()
    bundle(dest / "FixQD-0.666.zip", files)


if __name__ == "__main__":
    if PUBLIC.exists():
        rmtree(PUBLIC)
    (PUBLIC / "vendor").mkdir(parents=True)
    for name in ("index.html", "cards.html", "style.css", "favicon.svg", "app.js", "unpack.js", "cards.js"):
        copyfile(HERE / name, PUBLIC / name)
    for name in ("7zz.umd.js", "7zz.wasm", "License.txt", "unRarLicense.txt"):
        copyfile(HERE / "node_modules/7z-wasm" / name, PUBLIC / "vendor" / name)
    copyfile(HERE / "node_modules/fflate/umd/index.js", PUBLIC / "vendor/fflate.js")
    copyfile(HERE / "node_modules/fflate/LICENSE", PUBLIC / "vendor/fflate-LICENSE.txt")
    patches = (HERE / "j2me/patches.json").read_text()
    (PUBLIC / "j2me.js").write_text("globalThis.NGagePatches = " + patches + ";\n" + (HERE / "j2me.js").read_text())
    ids = (HERE / "card-ids.json").read_text()
    (PUBLIC / "card.js").write_text("globalThis.NGageCardIds = " + ids + ";\n" + (HERE / "card.js").read_text())
    bundle_fixqd(PUBLIC)
    print("Built the firmware and card pages in public/")
