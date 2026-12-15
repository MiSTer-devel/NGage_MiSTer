# SPDX-License-Identifier: GPL-2.0-or-later
"""Build matching N-Gage startup files for releases and the command-line tools."""
import hashlib
from pathlib import Path
from struct import pack
from zlib import crc32

SECTOR = 65536
SECTORS = 64
PMM_SIZE = 64 * 1024
RECORDS_AT = 0x20
MODULE = Path(__file__).resolve().parent / "fixqd" / "FixQD.mdl"
MODULE_SHA256 = "079beeb7045c468b475354f2e318e07d5eabacbd73864f5afc93272f095d3ef8"


def crc(data):
    # LFFS stores the running CRC-32 before the final XOR.
    return pack("<I", crc32(data) ^ 0xffffffff)


def descriptor(body):
    # The first byte changes as a record is committed or superseded.
    # CRC covers its initial value (zero for all records we emit).
    return b"\x8c" + body[1:] + crc(body)


def entry(name, child):
    """One directory entry, followed by the backwards length and end marker."""
    text = name.encode("utf-16le")
    size = (12 + len(text) + 3) & ~3
    item = pack("<III", size, child, 0) + text
    return item.ljust(size, b"\0") + pack("<iI", -size, 0)


def qd_drive():
    """Create a Symbian Logging Flash File System (LFFS) containing just FixQD."""
    module = MODULE.read_bytes()
    if hashlib.sha256(module).hexdigest() != MODULE_SHA256:
        raise ValueError("expected the original FixQD 0.666 module")

    image = bytearray(b"\xff" * (SECTOR * SECTORS))
    # The geometry and format words are those written by RH-29 4.10.
    # Each erase block has a 48-byte header. The last one stays spare.
    for number in range(SECTORS):
        base = number * SECTOR
        header = pack("<11I", number, 0x503aeae0, number + 1, number, SECTOR, SECTORS,
                      0x001c0002, 0x0a0e0040, 0x02000080, 0x6400c810, 0x0004000c)
        image[base:base + 48] = header + crc(header)
        if number < SECTORS - 1:
            mark = pack("<6I", 0x200, 0x80000001, number + 1, number, number, 0)
            image[base + 48:base + 76] = descriptor(mark)

    # All the records fit in the first sector. After the two reserved slots,
    # 28-byte descriptors grow up, and halfword-aligned contents grow down.
    # References are one-based slot numbers. These are complete records,
    # so no pending writes or directory edits have to be replayed at boot.
    slot, end = 3, SECTOR

    def record(kind, obj, page, data):
        nonlocal slot, end
        at = 48 + 28 * (slot - 1)
        end -= (len(data) + 1) & ~1
        if at + 28 > end:
            raise ValueError("initial volume exceeds the first erase block")
        image[end:end + len(data)] = data
        seq = 1 if slot == 3 else slot - 1
        fields = pack("<BBHIIIHH", 0, kind, int(kind != 1), 0x80000000 | seq,
                      obj, page, end // 2 if data else 0, len(data))
        image[at:at + 28] = descriptor(fields + (crc(data) if data else bytes(4)))
        slot += 1
        return slot - 1

    def node(obj, kind, data):
        # File, directory and internal objects each have a 64-byte header.
        # LFFS stores the high half of the Symbian time first. Use a fixed
        # epoch in 2004 for the file and directories, like the card tool.
        size = 64 if kind == 3 else 512
        attr = {1: 0x20, 2: 0x10, 3: 0}[kind]
        header = pack("<IHHIIIII", obj, 1, kind, len(data), size, attr, 0xe0ad8b if attr else 0, 0)
        for i, start in enumerate(range(0, len(data), size)):
            header += pack("<H", record(0x84, obj, i, data[start:start + size]))
        if len(header) > 64:
            raise ValueError("initial file needs indirect pages")
        return record(0x81, obj, 0, header.ljust(64, b"\0"))

    # Start with the empty index that the formatter writes, then retire it
    # once all the objects are in place. Object 4 is reserved.
    node(1, 3, b"")
    image[104] = 0x80
    volume = node(3, 3, pack("<I", 0x51444653) + bytes(32))
    root = node(2, 3, entry("System", 5))
    system = node(5, 2, entry("Recogs", 6))
    recogs = node(6, 2, entry("FixQD.mdl", 7))
    module_file = node(7, 1, module)
    table = pack("<6H", root, volume, 0, system, recogs, module_file)
    index = node(1, 3, table.ljust(64, b"\0"))
    record(1, index - 1, index, b"")  # checkpoint the index page and its header
    return bytes(image)


def settings(*, original=False):
    """EStart formats C: on 105 and mounts an existing filesystem on 100."""
    data = bytearray(b"\xff" * PMM_SIZE)

    def catalogue(word):
        return b"\xf0\xf0\xf8\xff\x02\x00PMMCAT" + pack("<IIIH", 1, word, 0xffffffff, 2)

    first = catalogue(0)
    data[:len(first)] = first
    # The QD uses eight 8 KiB sectors. Leave the remaining flash blank on
    # the original N-Gage so its NOS can set up four 16 KiB sectors.
    if not original:
        free = b"\xf0\xf0\xfe".ljust(12, b"\xff") + pack("<I", 1)
        for i in range(1, 8):
            at = i * 8192
            header = catalogue(0x20000) if i == 6 else free
            data[at:at + len(header)] = header

    # Startup.app can request these network defaults before NOS creates them.
    at = RECORDS_AT
    for group, number, value in [(212, 3, pack("<H", 105 if original else 100)),
                                 (50, 0, pack("<I", 0x200)), (50, 1, pack("<I", 4))]:
        end = at + 12 + len(value)
        data[at:end] = pack("<BBHIHH", 0xf4, group, number, 0xffffff55, len(value), end) + value
        at = end
    return bytes(data)


def images(*, original=False):
    return {
        "boot0.vhd": b"\xff" * (4 << 20) if original else qd_drive(),
        "boot1.vhd": settings(original=original),
    }
