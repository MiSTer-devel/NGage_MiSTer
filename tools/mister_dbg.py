#!/usr/bin/env -S uv run --quiet --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["pillow>=10"]
# ///
"""Decode the debug overlay in an uncropped MiSTer screenshot.

    tools/mister_dbg.py SHOT.png [SHOT.png ...]

Build with NGAGE_DEBUG=1, use direct_video=0 and turn on Debug overlay.
Capture the full 176 × 208 picture at an integer scale. The decoder
derives the scale from the image width. White pixels represent set bits,
most significant bit first. Each row of bits occupies three scanlines.

The first column starts at x=16. NGage.sv defines the word layout.

    y=0       Committed PC
    y=4       Reset, IRQ, FIQ, bus activity, CS0, CS1, save, reserved
    y=8–16    Bank 0 sources and IRQ/FIQ enables
    y=20–28   Kern::Fault category and reason at 0x0C0047F0–0x0C0047F8
    y=32–36   First trace PC, dump count, triggers and kernel text length
    y=40–52   Clock, date, audio peaks, dropped trace writes and dump status
    y=56–186  Per-second hardware counters from rtl/mister/dbg_counters.sv

The marker at x=56, y=8 selects the second column layout. NGE4 includes
exception counts, CPU mode times, process switches, cache maintenance,
display uploads, torn frames and frame intervals. The final rows give
sampled exception PCs and the low byte of the previous CPSR.
"""
import sys

from PIL import Image

NAMES = ["cpu_reset", "irq", "fiq", "bus", "cs0", "cs1", "save", "memtest"]


def bit(im, scale, x, y):
    r, g, b = im.getpixel((x * scale + scale // 2, y * scale + scale // 2))[:3]
    return 1 if r + g + b > 384 else 0


def decode(path):
    im = Image.open(path).convert("RGB")
    scale = im.width // 176
    if scale < 1 or im.width != 176 * scale or im.height != 208 * scale:
        return "%s: not a 176x208 integer-scaled capture (%dx%d)" % (path, im.width, im.height)
    pc = 0
    for i in range(32):
        pc = (pc << 1) | bit(im, scale, 16 + i, 1)
    bits = [bit(im, scale, 16 + i, 5) for i in range(8)]
    flags = " ".join("%s=%d" % (n, v) for n, v in zip(NAMES, bits))
    words = []
    for row in range(9, 9 + 4 * 45, 4):     # 12 fixed words, 33 counters
        w = 0
        for i in range(32):
            w = (w << 1) | bit(im, scale, 16 + i, row)
        words.append(w)
    cat = (words[3].to_bytes(4, "little") + words[4].to_bytes(4, "little")).rstrip(b"\0")
    cat = cat.decode("latin-1") if cat and all(32 <= c < 127 for c in cat) else ""
    w8, w9, w10, w11 = words[8], words[9], words[10], words[11]
    return "%s: pc=%08x %s src0=%08x en_irq0=%08x en_fiq0=%08x fault=%08x %08x %08x %r trace: pc=%08x dumps=%d triggers=%d text: %d bytes, %d dropped rtc: valid=%d %02d:%02d:%02d %04d-%02d-%02d audio: %d %d" % (
        path, pc, flags, words[0], words[1], words[2], words[3], words[4], words[5], cat,
        words[6], words[7] >> 24, (words[7] >> 16) & 0xFF, words[7] & 0xFFFF, w11 >> 24,
        w8 >> 31, (w8 >> 16) & 0x1F, (w8 >> 8) & 0x3F, w8 & 0x3F, w9 >> 16, (w9 >> 8) & 0xFF, w9 & 0xFF,
        w10 >> 16, w10 & 0xFFFF) + counters(words[12:45]) + exceptions(im, scale)


COL2_MARKS = {0x4E474532: 19, 0x4E474533: 27, 0x4E474534: 39}      # "NGE2", "NGE3", "NGE4": the number of counters
MODES = {0x10: "usr", 0x11: "fiq", 0x12: "irq", 0x13: "svc", 0x17: "abt", 0x1B: "und", 0x1F: "sys"}


def column2(im, scale):
    """The second column's counters and its five sampled words, or None when
    the capture has no marker."""
    def word(row):
        w = 0
        for i in range(32):
            w = (w << 1) | bit(im, scale, 56 + i, row)
        return w
    n = COL2_MARKS.get(word(9))
    if n is None:
        return None
    words = [word(row) for row in range(13, 13 + 4 * (n + 5), 4)]
    return words[:n], words[n:]


def exceptions(im, scale):
    col = column2(im, scale)
    if col is None:
        return ""
    w, sampled = col
    swi, irq, fiq, dabt, pabt, und, user = w[:7]
    p_swi, p_irq, p_fiq, p_dabt, p_pabt, p_und = w[7:13]
    u_instr, k_abt, k_swi, k_int, long1, long2 = w[13:19]
    swi_pc, dabt_pc, pabt_pc, und_pc, cpsr = sampled
    clk = 104_000_000
    pct = lambda n: 100.0 * n / clk
    other = clk - user - p_swi - p_irq - p_fiq - p_dabt - p_pabt - p_und
    mode = lambda b: "%s%s" % (MODES.get(b & 0x1F, "%02x" % (b & 0x1F)), "/T" if b & 0x20 else "")
    more = ""
    if len(w) >= 27:
        more = (" | mode clocks: svc %.2f%% und %.2f%% irq %.2f%% | kernel process switches %d/s: I-cache invalidations %d,"
                " I-TLB %d, D-TLB %d, D-cache clean loops %d" % (pct(w[19]), pct(w[20]), pct(w[21]), w[22], w[23], w[24], w[25], w[26]))
    if len(w) >= 39:
        up, up_und, up_user, torn, fresh, ended = w[27:33]
        more += (" | display: %d uploads ended, %.2f ms each (undefined mode %.0f%%, user %.0f%%), %d fresh and %d torn video frames,"
                 " fresh frames by video frames since the last 1:%d 2:%d 3:%d 4:%d 5-6:%d 7+:%d" % (
                     ended, 1000.0 * up / clk / max(ended, 1), 100.0 * up_und / max(up, 1), 100.0 * up_user / max(up, 1),
                     fresh, torn, w[33], w[34], w[35], w[36], w[37], w[38]))
    return (" | exceptions per s: swi %d irq %d fiq %d dabt %d pabt %d und %d"
            " | clocks: user %.2f%% after-swi %.2f%% after-irq %.2f%% after-fiq %.2f%% after-dabt %.2f%% after-pabt %.2f%% after-und %.2f%% other %.2f%%"
            " | user %.2f M instr | in privileged modes: %d abort/und %d swi %d irq/fiq | kernel calls >=4096 clk: %d, >=65536 clk: %d"
            " | swi sample pc=%08x (%s) last dabt pc=%08x (%s) pabt pc=%08x (%s) und pc=%08x (%s)" % (
                swi, irq, fiq, dabt, pabt, und,
                pct(user), pct(p_swi), pct(p_irq), pct(p_fiq), pct(p_dabt), pct(p_pabt), pct(p_und), pct(other),
                u_instr / 1e6, k_abt, k_swi, k_int, long1, long2,
                swi_pc, mode(cpsr), dabt_pc, mode(cpsr >> 8), pabt_pc, mode(cpsr >> 16), und_pc, mode(cpsr >> 24)) + more)


def counters(w):
    # per second: frames, pixels, instructions retired, wait-for-interrupt
    # clocks, bus wait clocks on the SDRAM / the flash / elsewhere, bus beats;
    # then the CPU's stall taps (clocks): the data side's bus wait, the
    # combined FIFO-full OR fetch-wait, no instruction out of the fetch FIFO, the issue, shifter and
    # decode stalls; the ALU's and writeback's flush counts; uops and replays.
    # NGAGE_CORE_ARM9 keeps this wire format. Its nearest equivalents are:
    # data = backend HOLD/reload/retry/return, code = fetch wait/full,
    # nofifo = no S-entry instruction, issue = D2 hazard or S/A unavailable,
    # shifter = register-shift/multiply wait, decode = W CP15 occupancy,
    # alu flush = registered A redirect, wb flush = W exception/serial/PC
    # recovery. Scalar misses retain operands and do not count as replays.
    # uops/instructions count W retirement.
    # Next are the MMC card counters (512-byte blocks completed, data-phase
    # clocks, wire-wait-for-Linux clocks), and the D-cache's events (load-miss
    # fills, store-miss fills, line write-backs, uncached completions)
    frames, pix, retired, wfi, wsd, wfl, wot, beats = w[:8]
    dstall, cstall, nofifo, s_issue, s_shift, s_dec, clr_alu, clr_wb, uops, replays = w[8:18]
    mmc_blks, mmc_data, mmc_wait = w[18:21]
    dc_ld, dc_st, dc_wb, dc_unc = w[21:25]   # D-cache: load-miss fills, store-miss fills, write-backs, uncached completions
    # New counter indices 25..32 = overlay words 37..44, rows 156..186:
    # FIFO full; raw fetch wait; demand fill completions (including faults);
    # fetch wait AND !FIFO full; demand fill wait behind DATA; demand fill
    # wait for the external arbiter/self-test; I-TLB beats; D-TLB beats.
    # The wait clocks overlap the old code counter and bus target counters.
    fifo_full, fetch_wait, ic_fill, ic_wait, ic_merge, ic_arb, itlb, dtlb = w[25:33]
    clk = 104_000_000
    pct = lambda n: 100.0 * n / clk
    return " | per s: %d frames, %d px, %.2f M instr, idle %.1f%%, bus wait sdram %.1f%% flash %.1f%% other %.1f%%, %d beats | stalls: data %.1f%% code-combined %.1f%% nofifo %.1f%% issue %.1f%% shifter %.1f%% decode %.1f%%, flush alu %d wb %d, %.2f M uops, %d replays, mmc %d blk/s data %.1f%% wait %.1f%% | dcache %d ld-fill %d st-fill %d wb %d unc | icache %d demand-fill fifo-full %.1f%% fetch-wait %.1f%% true-wait %.1f%% fill-merger-wait %.1f%% fill-grant-wait %.1f%% | tlb %d I-beats %d D-beats" % (
        frames, pix, retired / 1e6, pct(wfi), pct(wsd), pct(wfl), pct(wot), beats,
        pct(dstall), pct(cstall), pct(nofifo), pct(s_issue), pct(s_shift), pct(s_dec), clr_alu, clr_wb, uops / 1e6, replays,
        mmc_blks, pct(mmc_data), pct(mmc_wait), dc_ld, dc_st, dc_wb, dc_unc,
        ic_fill, pct(fifo_full), pct(fetch_wait), pct(ic_wait), pct(ic_merge), pct(ic_arb), itlb, dtlb)


if __name__ == "__main__":
    for p in sys.argv[1:]:
        print(decode(p))
