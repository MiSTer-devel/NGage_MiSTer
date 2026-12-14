#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Send input and capture screenshots on MiSTer with Python 3.

    ssh mister 'python3 /tmp/mister_input.py tap f12'
    ssh mister 'python3 /tmp/mister_input.py shot'
    ssh mister 'python3 /tmp/mister_input.py grab'

tools/jev_play.py copies this script to /tmp and starts it with
python3 /tmp/mister_input.py serve PORT. The server accepts one TCP
command per line and creates virtual devices through /dev/uinput.

    tap KEY          Press a key for about 40 ms
    hold KEY MS      Hold a key for MS milliseconds
    pad BUTTON MS    Hold a, b, x, y, l, r, select or start
    shot             Save a MiSTer screenshot under /media/fat/screenshots
    grab             Read the scaler buffer into a PNG under /tmp
    quit             Stop the server

The first pad command creates a gamepad. MiSTer uses its default mapping
unless config/inputs/NGage_input_1209_4e47_v3.map exists.

The server replies with "ok <board time>" or "err <reason>". Screenshot
replies include the path. Use grab to avoid the on-screen notification
and remove the temporary PNG after reading it.
"""
import fcntl, mmap, os, socket, struct, sys, time, zlib

KEYS = {"esc": 1, "1": 2, "2": 3, "3": 4, "4": 5, "5": 6, "6": 7, "7": 8, "8": 9, "9": 10, "0": 11,
        "backspace": 14, "p": 25, "lbracket": 26, "rbracket": 27, "enter": 28,
        "a": 30, "s": 31, "grave": 41, "z": 44, "x": 45, "space": 57,
        "f1": 59, "f2": 60, "f3": 61, "f4": 62, "f5": 63, "f8": 66, "f12": 88,
        "up": 103, "down": 108, "left": 105, "right": 106, "home": 102,
        "sysrq": 99, "kpasterisk": 55, "kpslash": 98, "lshift": 42}
# Gamepad buttons by the names of Main's default map for a pad it does not
# know (input.cpp def_mmap): A east, B south, X north, Y west.
PAD = {"a": 0x131, "b": 0x130, "x": 0x133, "y": 0x134, "l": 0x136, "r": 0x137,
       "select": 0x13A, "start": 0x13B}
EV_SYN, EV_KEY = 0, 1
UI_SET_EVBIT, UI_SET_KEYBIT = 0x40045564, 0x40045565
UI_DEV_CREATE, UI_DEV_DESTROY = 0x5501, 0x5502
SHOTS = "/media/fat/screenshots"
# The scaler's input frame buffer in the FPGA's half of the DDR3, as Main's
# scaler.cpp reads it: a header (1, 1, header size, attributes, width,
# height, line length, all big-endian 16-bit after the two marks), then
# 24-bit RGB lines.
SCALER_BASE, SCALER_SIZE = 0x20000000, 2048 * 3 * 1024


class Keyboard:
    def __init__(self, name="NGage driver"):
        self.fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
        # look like a whole USB keyboard: every key code, scan codes, autorepeat
        fcntl.ioctl(self.fd, UI_SET_EVBIT, EV_KEY)
        fcntl.ioctl(self.fd, UI_SET_EVBIT, EV_SYN)
        fcntl.ioctl(self.fd, UI_SET_EVBIT, 0x04)          # EV_MSC
        fcntl.ioctl(self.fd, UI_SET_EVBIT, 0x14)          # EV_REP
        fcntl.ioctl(self.fd, 0x40045568, 0x04)            # UI_SET_MSCBIT MSC_SCAN
        for code in range(1, 249):
            fcntl.ioctl(self.fd, UI_SET_KEYBIT, code)
        # struct uinput_user_dev: name[80], input_id {bustype, vendor, product, version},
        # ff_effects_max, absmax[64], absmin[64], absfuzz[64], absflat[64]
        dev = struct.pack("80sHHHHI", name.encode(), 0x03, 0x046D, 0xC31C, 0x0110, 0) + b"\0" * (4 * 64 * 4)
        os.write(self.fd, dev)
        fcntl.ioctl(self.fd, UI_DEV_CREATE)
        time.sleep(0.5)          # let Main pick the new device up

    def event(self, etype, code, value):
        os.write(self.fd, struct.pack("llHHi", 0, 0, etype, code, value))

    def key(self, name, down):
        self.event(0x04, 0x04, KEYS[name])             # MSC_SCAN, as a real keyboard sends
        self.event(EV_KEY, KEYS[name], 1 if down else 0)
        self.event(EV_SYN, 0, 0)

    def tap(self, name, ms=40):
        t = time.time()
        self.key(name, True)
        time.sleep(ms / 1000.0)
        self.key(name, False)
        return t

    def close(self):
        try:
            fcntl.ioctl(self.fd, UI_DEV_DESTROY)
        finally:
            os.close(self.fd)


class Pad:
    def __init__(self, name="NGage pad"):
        self.fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
        fcntl.ioctl(self.fd, UI_SET_EVBIT, EV_KEY)
        fcntl.ioctl(self.fd, UI_SET_EVBIT, EV_SYN)
        for code in sorted(PAD.values()):
            fcntl.ioctl(self.fd, UI_SET_KEYBIT, code)
        dev = struct.pack("80sHHHHI", name.encode(), 0x03, 0x1209, 0x4E47, 0x0100, 0) + b"\0" * (4 * 64 * 4)
        os.write(self.fd, dev)
        fcntl.ioctl(self.fd, UI_DEV_CREATE)
        time.sleep(3.0)          # Main opens a new device a moment after it appears

    def hold(self, name, ms):
        code = PAD[name]
        t = time.time()
        for value in (1, 0):
            os.write(self.fd, struct.pack("llHHi", 0, 0, EV_KEY, code, value))
            os.write(self.fd, struct.pack("llHHi", 0, 0, EV_SYN, 0, 0))
            if value:
                time.sleep(ms / 1000.0)
        return t

    def close(self):
        try:
            fcntl.ioctl(self.fd, UI_DEV_DESTROY)
        finally:
            os.close(self.fd)


pad = None


def newest_shot(after):
    best = None
    for root, _, files in os.walk(SHOTS):
        for f in files:
            if f.endswith(".png"):
                p = os.path.join(root, f)
                try:
                    m = os.path.getmtime(p)
                except OSError:
                    continue
                if m >= after - 1 and (best is None or m > best[0]):
                    best = (m, p)
    return best[1] if best else None


_shot_n = 0


def shot(kb):
    """Main's own screenshot through its command pipe: `screenshot NAME`, then
    the file it writes under /media/fat/screenshots/<core>/<stamp>-NAME.png."""
    global _shot_n
    _shot_n += 1
    name = "jev%d-%d" % (os.getpid() % 1000, _shot_n)
    t = time.time()
    with open("/dev/MiSTer_cmd", "w") as f:
        f.write("screenshot %s\n" % name)
    deadline = time.time() + 4
    while time.time() < deadline:
        time.sleep(0.05)
        for root, _, files in os.walk(SHOTS):
            for f in files:
                if f.endswith("-%s.png" % name):
                    p = os.path.join(root, f)
                    try:
                        with open(p, "rb") as image:
                            image.seek(-12, os.SEEK_END)
                            if image.read() == b"\x00\x00\x00\x00IEND\xaeB\x60\x82":
                                return t, p
                    except (OSError, ValueError):
                        pass  # The screenshot writer has not finished yet.
    return t, None


_grab_n = 0


def grab():
    """The picture from the scaler's frame buffer as a PNG in /tmp."""
    global _grab_n
    t = time.time()
    fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
    try:
        m = mmap.mmap(fd, SCALER_SIZE, mmap.MAP_SHARED, mmap.PROT_READ, offset=SCALER_BASE)
    finally:
        os.close(fd)
    try:
        if m[0] != 1 or m[1] != 1:
            return t, None
        header, _, width, height, line = struct.unpack(">5H", m[2:12])
        if not (0 < width <= 2048 and 0 < height <= 2048 and line >= width * 3
                and header + height * line <= SCALER_SIZE):
            return t, None
        rows = b"".join(b"\0" + m[header + y * line:header + y * line + width * 3] for y in range(height))
    finally:
        m.close()

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    _grab_n += 1
    path = "/tmp/ngage-grab-%d-%d.png" % (os.getpid(), _grab_n)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(rows, 6)) + chunk(b"IEND", b""))
    return t, path


def run(kb, line):
    parts = line.strip().split()
    if not parts:
        return "err empty"
    cmd = parts[0]
    try:
        if cmd == "tap" and len(parts) == 2:
            return "ok %.3f" % kb.tap(parts[1])
        if cmd == "hold" and len(parts) == 3:
            return "ok %.3f" % kb.tap(parts[1], int(parts[2]))
        if cmd == "pad" and len(parts) == 3:
            global pad
            if parts[1] not in PAD:
                return "err unknown button"
            if pad is None:
                pad = Pad()
            return "ok %.3f" % pad.hold(parts[1], int(parts[2]))
        if cmd == "shot":
            t, p = shot(kb)
            return "ok %.3f %s" % (t, p) if p else "err no screenshot file appeared"
        if cmd == "grab":
            t, p = grab()
            return "ok %.3f %s" % (t, p) if p else "err no picture in the scaler's buffer"
    except KeyError:
        return "err unknown key"
    return "err bad command"


def serve(port):
    kb = Keyboard()
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", port))
    srv.listen(1)
    sys.stdout.write("serving on %d\n" % port)
    sys.stdout.flush()
    try:
        while True:
            conn, _ = srv.accept()
            f = conn.makefile("rw")
            for line in f:
                if line.strip() == "quit":
                    return
                f.write(run(kb, line) + "\n")
                f.flush()
            conn.close()
    finally:
        kb.close()
        if pad:
            pad.close()


def main():
    if len(sys.argv) >= 2 and sys.argv[1] == "serve":
        return serve(int(sys.argv[2]) if len(sys.argv) > 2 else 9123)
    if sys.argv[1:] == ["grab"]:          # needs no keyboard
        return print(run(None, "grab"))
    kb = Keyboard()
    try:
        print(run(kb, " ".join(sys.argv[1:])))
    finally:
        kb.close()
        if pad:
            pad.close()


if __name__ == "__main__":
    main()
