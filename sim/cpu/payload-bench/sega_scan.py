"""Original Sega Rally full-screen loop and its native FbsCli hot callees."""

import re
import struct
from collections import Counter

import game
from game import digest

PIXELS = 176 * 208
ENTRY, LAST = 0x1DCC4, 0x1DCF4
SRC, DEST, OBJECT = 0x80020000, 0x80004000, 0x80000800
STACK = 0x80018000
FBS_BASE = 0x50500000
INC_X_POS, SET_PIXEL = 62, 105
IMPORTS = {0x3C178: INC_X_POS, 0x3C17C: SET_PIXEL}


def fixture(firmware, fixtures):
    code = game.image('sega', fixtures)
    for iat, ordinal in IMPORTS.items():
        assert struct.unpack_from('<I', code, iat)[0] == ordinal
    exports = {
        INC_X_POS: firmware.export('FbsCli.dll', INC_X_POS, 0x4EAD),
        SET_PIXEL: firmware.export('FbsCli.dll', SET_PIXEL, 0x4DA1),
    }
    src = [(i * 1297 ^ (i >> 1) ^ 0x73AA) & 0xFFFF for i in range(PIXELS)]
    initial = [(0x45B3 + i * 17) & 0xFFFF for i in range(PIXELS)]
    final = [prior if pixel & 0x8000 else pixel for pixel, prior in zip(src, initial)]
    written = sum((value & 0x8000) == 0 for value in src)
    guard = bytes.fromhex('b579e31c') * 8

    # Exactly the fields read by SetPixel and IncXPos. Begin's original
    # 16bpp branch sets mask=0xffff, step=16, X shift=0 at (0,0); the
    # native cursor wraps to base at the bitmap end. OS ownership is outside
    # this steady-state replay. Adjacent object bytes are checked unchanged.
    obj = struct.pack('<10I', 0, DEST, DEST, DEST + PIXELS * 2, 16, 1, 0, 0xFFFF, 88, 0)
    saved = max(i for i, value in enumerate(src) if value < 0x8000)
    stack = struct.pack('<II', saved, game.BASE + 0x1DCE4)
    writes = [
        (SRC - 32, guard + game.halfwords(src) + guard),
        (DEST - 32, guard + game.halfwords(initial) + guard),
        (OBJECT - 32, guard + obj + guard),
        (STACK - 40, guard + bytes(8) + guard),
    ]
    checks = [
        writes[0],
        (DEST - 32, guard + game.halfwords(final) + guard),
        writes[2],
        (STACK - 40, guard + stack + guard),
    ]
    case = dict(
        id='sega-scan',
        operations=PIXELS,
        unit='pixels visited',
        written_pixels=written,
        regs={4: 0, 5: OBJECT, 6: SRC},
        stack=STACK,
        counter=0x80018400,
        writes=writes,
        checks=checks,
        exports=exports,
        warmups=2,
        samples=5,
    )
    return case, code


def payload(case, code, symbols):
    # Keep exact loop and veneer bytes at their normal E32 offsets. Only
    # the IAT entries are linked and an outside-the-loop return shim added.
    data = bytearray(max(IMPORTS) + 4)
    data[ENTRY : LAST + 4] = code[ENTRY : LAST + 4]
    data[LAST + 4 : LAST + 12] = struct.pack('<II', 0xE51FF004, symbols['loop_return'])
    data[0x35018:0x35038] = code[0x35018:0x35038]
    for iat, ordinal in IMPORTS.items():
        struct.pack_into('<I', data, iat, case['exports'][ordinal])
    return bytes(data)


def assembly(case, bad, standard):
    asm = game.assembly(case, ENTRY, False, standard)  # game assembly uses section RAM
    setup = ' str r0,[r4,r5]\n mcr p15,0,r4,c2,c0,0'
    assert asm.count(setup) == 1
    asm = asm.replace(
        setup,
        """ str r0,[r4,r5]
 ldr r0,=0x50300c0e
 ldr r5,=0x1414
 str r0,[r4,r5]
 mcr p15,0,r4,c2,c0,0""",
    )
    # The source is immutable. Its init bytes are also its expected bytes,
    # so the wrapper need not store a second 73 KiB copy. Flip an expected
    # destination byte for the negative control.
    pattern = r'^expected_0:\n\.byte [^\n]+$'
    if bad:
        before, expected = re.search(r'(^expected_1:\n\.byte )([^\n]+)$', asm, re.M).groups()
        values = expected.split(',')
        values[32] = str(int(values[32]) ^ 1)
        asm = asm.replace(before + expected, before + ','.join(values), 1)
    asm, count = re.subn(pattern, '.set expected_0, init_0', asm, count=1, flags=re.M)
    assert count == 1
    return asm


def verify(case, code, firmware):
    from unicorn import UC_ARCH_ARM, UC_HOOK_CODE, UC_HOOK_MEM_WRITE, UC_MODE_ARM, Uc
    from unicorn.arm_const import UC_ARM_REG_CPSR, UC_ARM_REG_PC, UC_ARM_REG_R0, UC_ARM_REG_SP

    cpu = Uc(UC_ARCH_ARM, UC_MODE_ARM)
    cpu.mem_map(game.BASE, 0x100000)
    cpu.mem_write(game.BASE, payload(case, code, {'loop_return': 0}))
    cpu.mem_map(FBS_BASE, 0x100000)
    cpu.mem_write(FBS_BASE, firmware)
    cpu.mem_map(game.RAM, 0x40000)
    for address, raw in case['writes']:
        cpu.mem_write(address, raw)
    for reg, value in case['regs'].items():
        cpu.reg_write(UC_ARM_REG_R0 + reg, value)
    cpu.reg_write(UC_ARM_REG_CPSR, 0x13)
    cpu.reg_write(UC_ARM_REG_SP, STACK)
    pcs, stores, suffixes = Counter(), Counter(), Counter()

    def execute(cpu, address, size, unused):
        pcs.update([address])
        if FBS_BASE <= address < FBS_BASE + len(firmware) and size == 4:
            first, last = struct.unpack_from('<HH', firmware, address - FBS_BASE)
            if first & 0xF800 == 0xF000 and last & 0xF800 == 0xF800:
                suffixes[address + 2] += 1

    cpu.hook_add(UC_HOOK_CODE, execute)
    cpu.hook_add(UC_HOOK_MEM_WRITE, lambda c, t, a, n, v, u: stores.update([a]))
    stop = game.BASE + LAST + 4
    cpu.emu_start(game.BASE + ENTRY, stop, count=5000000)
    assert cpu.reg_read(UC_ARM_REG_PC) == stop
    assert cpu.reg_read(UC_ARM_REG_SP) == STACK
    for pc in range(ENTRY, LAST + 4, 4):
        assert pcs[game.BASE + pc] == PIXELS, (hex(pc), pcs[game.BASE + pc])
    assert pcs[case['exports'][SET_PIXEL] & ~1] == case['written_pixels']
    assert pcs[case['exports'][INC_X_POS] & ~1] == PIXELS
    assert all(
        game.BASE <= pc < game.BASE + 0x100000 or FBS_BASE <= pc < FBS_BASE + 0x100000 for pc in pcs
    )
    assert (
        sum(count for addr, count in stores.items() if DEST <= addr < DEST + PIXELS * 2)
        == 2 * case['written_pixels']
    )
    outputs = []
    for address, want in case['checks']:
        got = bytes(cpu.mem_read(address, len(want)))
        assert got == want, (
            hex(address),
            next((i for i, (x, y) in enumerate(zip(got, want)) if x != y), None),
        )
        outputs.append(dict(address=hex(address), bytes=len(got), sha256=digest(got)))
    return dict(
        status='PASS',
        payload_instructions=sum(n for pc, n in pcs.items() if pc < FBS_BASE),
        helper_instructions=sum(n for pc, n in pcs.items() if pc >= FBS_BASE),
        written_pixels=case['written_pixels'],
        memory_writes=sum(stores.values()),
        outputs=outputs,
        thumb_bl_suffixes={hex(pc): n for pc, n in suffixes.items()},
        loop_sha256=digest(code[ENTRY : LAST + 4]),
        native_exports={ordinal: hex(target) for ordinal, target in case['exports'].items()},
    )
