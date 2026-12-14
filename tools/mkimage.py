#!/usr/bin/env python3
"""Build cs0.bin (16 MiB) and cs1.bin (8 MiB) for N-Gage QD (RH-29).

  python3 -I tools/mkimage.py phoenix RH2941.0C1 RH2941.021 -o build/coreboot
  python3 -I tools/mkimage.py flat CS0.bin CS1.bin -o build/coreboot

Phoenix mode combines the MCU file and its language pack. The pack
supplies the ranges in PACK_AREAS. Flat mode takes two raw flash dumps.
On MiSTer use the names boot0.rom for CS0 and boot1.rom for CS1.

The tool decodes the NOS area to check the bootstrap's MD5 table at
CS0 offset 0x8F00, then restores the scrambled bytes before writing.
Use --plain only for disassembly. Both MiSTer and QEMU expect raw flash.
"""
import argparse
import hashlib
import importlib.util
import os
import sys

CS0_SIZE = 16 << 20
CS1_SIZE = 8 << 20
CS1_BASE = 0x02000000
ROM_VA = 0x50000000
TABLE = (0x8F00, 0x8F18)          # the entries the bootstrap checks (0x359C, 0x35A0)
PHONE_DATA = (0x12C, 0x164)       # the 56 per-phone bytes: [start, end)


def fail(msg):
    sys.stderr.write("mkimage: %s\n" % msg)
    sys.exit(1)


# ---------------------------------------------------------------- input

def load_tool(name):
    sys.dont_write_bytecode = True      # no __pycache__ next to the tools
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), name + ".py")
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


# The language pack's areas, [start, end) in the files' addresses: the first
# 64 KB of CS0 (which every pack writes again, with its own entry in the
# integrity table), its ROM at the top of CS0 and the top of CS1's firmware
# half. The host assembler takes these bytes from the pack and the rest
# from the MCU file.
PACK_AREAS = ((0x00000000, 0x00010000), (0x00F00000, 0x01000000), (0x02330000, 0x02400000))


def pack_area(addr):
    return any(a <= addr < b for a, b in PACK_AREAS)


# The Phoenix flash files the core is built against (RH-29 software 4.10, the
# retail firmware): the SHA-256 of the whole file, and what it is. Anything
# else fails unless --force. Another of 4.10's language packs is fine with
# --force; another version's files give an image for another phone.
KNOWN_INPUTS = {
    "3ce529d6fbcd6db1f4290fabe8b70c62242a23444c4fa74caec42657d12ab4a0": "RH2941.0C1 (RH-29 4.10, the MCU file)",
    "657c2d1bafbad6797732c86892999a9e201e10961ee8c1801b0b6cc73bb41fa5": "RH2941.021 (RH-29 4.10, the language pack of the Romania variant)",
}


def check_input(path, force):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    digest = h.hexdigest()
    if digest in KNOWN_INPUTS:
        print("%s: %s" % (path, KNOWN_INPUTS[digest]))
        return
    msg = ("%s is not one of the RH-29 4.10 Phoenix files (RH2941.0C1 and RH2941.021; sha256 %s). "
           "The core is built against 4.10: another of its language packs works, another version "
           "does not boot. --force goes on anyway." % (path, digest))
    if force:
        sys.stderr.write("mkimage: warning: %s\n" % msg)
    else:
        fail(msg)


def from_phoenix(files, force=False):
    fls = load_tool("fls2bin")
    cs0 = bytearray(b"\xFF" * CS0_SIZE)
    cs1 = bytearray(b"\xFF" * CS1_SIZE)
    if len(files) != 2:
        fail("phoenix takes the MCU file and a language pack, in that order")
    for pack, path in enumerate(files):
        check_input(path, force)
        _, records = fls.load(path)
        placed = left = 0
        for r in records:
            if "addr" not in r or r["type"] == 0x2E:
                continue
            a, d = r["addr"], r["data"]
            if 0 <= a and a + len(d) <= CS0_SIZE:
                img, base = cs0, 0
            elif CS1_BASE <= a and a + len(d) <= CS1_BASE + CS1_SIZE:
                img, base = cs1, CS1_BASE
            else:
                fail("%s: a block at 0x%08X (%d bytes) is outside CS0 and CS1" % (path, a, len(d)))
            if r.get("h_ok") is False:
                fail("%s: block at 0x%08X: header checksum mismatch" % (path, a))
            for i, b in enumerate(d):
                if pack_area(a + i) == bool(pack):
                    img[a + i - base] = b
                    placed += 1
                else:
                    left += 1
        print("%s: %d bytes of flash data%s" % (path, placed,
              " (%d more belong to the %s and are left to it)" % (left, "MCU file" if pack else "language pack")
              if left else ""))
    return cs0, cs1


def from_flat(cs0_path, cs1_path):
    cs0 = bytearray(open(cs0_path, "rb").read())
    cs1 = bytearray(open(cs1_path, "rb").read())
    if len(cs0) != CS0_SIZE:
        fail("%s: %d bytes, CS0 is %d" % (cs0_path, len(cs0), CS0_SIZE))
    if len(cs1) != CS1_SIZE:
        fail("%s: %d bytes, CS1 is %d" % (cs1_path, len(cs1), CS1_SIZE))
    return cs0, cs1


# ---------------------------------------------------------------- checks

def rom_read(cs0, cs1, va, length):
    """ROM virtual addresses as the bootstrap's page table maps them."""
    out = bytearray()
    x = va - ROM_VA
    end = x + length
    for va_off, img, off, n in ((0x0000000, cs0, 0x000000, 0xF00000),
                                (0x0F00000, cs1, 0x000000, 0x400000),
                                (0x1300000, cs0, 0xF00000, 0x0F0000)):
        a, b = max(x, va_off), min(end, va_off + n)
        if a < b:
            out += img[a - va_off + off:b - va_off + off]
    if len(out) != length:
        fail("ROM 0x%08X+0x%X is outside the mapped ROM" % (va, length))
    return bytes(out)


def check_table(cs0, cs1):
    ok = True
    for entry in TABLE:
        start = int.from_bytes(cs0[entry:entry + 4], "little")
        end = int.from_bytes(cs0[entry + 4:entry + 8], "little")
        if start == 0xFFFFFFFF and end == 0xFFFFFFFF:
            print("integrity entry 0x%X: erased, skipped (as the bootstrap does)" % entry)
            continue
        if end < start:
            fail("integrity entry 0x%X: end 0x%08X before start 0x%08X" % (entry, end, start))
        digest = hashlib.md5(rom_read(cs0, cs1, start, end - start + 1)).digest()
        stored = bytes(cs0[entry + 8:entry + 24])
        good = digest == stored
        ok &= good
        print("integrity entry 0x%X: 0x%08X-0x%08X %s (%s)" % (entry, start, end, "matches" if good else
              "DOES NOT MATCH: the bootstrap would stop", stored.hex()))
    return ok


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("mode", choices=("phoenix", "flat"))
    p.add_argument("inputs", nargs="+")
    p.add_argument("-o", "--outdir", default=".", help="output directory (default current directory)")
    p.add_argument("--phone-data", metavar="DUMP", help="restore 56 device-specific bytes at CS0 offset 0x12C from a ROM dump")
    p.add_argument("--no-patches", action="store_true", help="ignore MD5 mismatches for inspection")
    p.add_argument("--plain", action="store_true", help="write decoded CS0 for disassembly")
    p.add_argument("--force", action="store_true", help="allow Phoenix files with different SHA-256 hashes, such as another 4.10 language pack")
    a = p.parse_args()
    if a.mode == "phoenix":
        cs0, cs1 = from_phoenix(a.inputs, a.force)
    else:
        if len(a.inputs) != 2:
            fail("flat takes CS0.bin and CS1.bin")
        cs0, cs1 = from_flat(*a.inputs)

    if a.phone_data:
        dump = open(a.phone_data, "rb").read(PHONE_DATA[1])
        if len(dump) < PHONE_DATA[1] or dump[0x128:0x12C] != b"KaeP":
            fail("%s: not a ROM dump from flash 0 (no \"KaeP\" at 0x128)" % a.phone_data)
        cs0[PHONE_DATA[0]:PHONE_DATA[1]] = dump[PHONE_DATA[0]:PHONE_DATA[1]]
        print("per-phone bytes 0x%X-0x%X from %s" % (PHONE_DATA[0], PHONE_DATA[1] - 1, a.phone_data))
    elif all(b == 0xFF for b in cs0[PHONE_DATA[0]:PHONE_DATA[1]]):
        print("note: the per-phone bytes at CS0 0x%X are erased (as in the flash files); --phone-data restores them"
              % PHONE_DATA[0])

    # From here on CS0 is what the phone reads: the scrambled area decoded.
    scr = load_tool("nos_scramble")
    area = scr.decode_image(cs0)
    if area:
        print("CS0 0x%X-0x%X is scrambled in flash (header 0x%X): decoded for integrity checks"
              % (area[0], area[1] - 1, scr.HEADER[0]))
    else:
        print("note: the image names no scrambled area at CS0 0x%X" % scr.HEADER[0])

    ok = check_table(cs0, cs1)

    if a.plain:
        print("--plain: CS0 is written decoded; the core and the model expect it as flash stores it")
    else:
        scr.encode_image(cs0, area)
    os.makedirs(a.outdir, exist_ok=True)
    for name, img in (("cs0.bin", cs0), ("cs1.bin", cs1)):
        out = os.path.join(a.outdir, name)
        open(out, "wb").write(img)
        print("wrote %s (%d bytes, md5 %s)" % (out, len(img), hashlib.md5(img).hexdigest()))
    if not ok and not a.no_patches:
        fail("an integrity digest does not match; the images would not boot")
    return 0


if __name__ == "__main__":
    sys.exit(main())
