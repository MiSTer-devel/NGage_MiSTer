#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Run against the Linux --test build only. No Bluetooth hardware is used."""

import os
import select
import socket
import subprocess
import tempfile
import termios
import unittest
from pathlib import Path

BIN = os.environ.get("NGAGE_RADIO_TEST", "build/bt/radio/ngage-bt-radio-test")
RESET = b"\0\0"


def frame(h4):
    return (len(h4) + 1).to_bytes(2, "big") + h4[:1] + b"\0" + h4[1:]


def complete(cmd, data=b"", status=0):
    return bytes([4, 14, 4 + len(data), 1, cmd[1], cmd[2], status]) + data


class RadioTest(unittest.TestCase):
    def setUp(self):
        self.assertEqual(Path(BIN).name, "ngage-bt-radio-test")
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.core = Path(tmp.name, "core")
        self.core.write_text("NGage")
        self.radio, self.child = socket.socketpair(
            socket.AF_UNIX, socket.SOCK_SEQPACKET
        )
        self.radio.settimeout(3)
        self.addCleanup(self.radio.close)
        self.addCleanup(self.child.close)
        self.master, self.slave = os.openpty()
        self.addCleanup(os.close, self.master)
        self.addCleanup(os.close, self.slave)
        self.saved = termios.tcgetattr(self.slave)

    def start(self, *args, **extra):
        fd = self.child.fileno()
        env = dict(
            os.environ,
            RADIO_FD=str(fd),
            RADIO_CORE=str(self.core),
            RADIO_UART=os.ttyname(self.slave),
            **extra,
        )
        self.proc = subprocess.Popen(
            [BIN, *args, "hci9"], env=env, pass_fds=[fd], stderr=subprocess.PIPE
        )

        def cleanup():
            if self.proc.poll() is None:
                self.proc.kill()
                self.proc.wait()
            self.proc.stderr.close()
            self.assertEqual(termios.tcgetattr(self.slave), self.saved)

        self.addCleanup(cleanup)

    def finish(self, code=0):
        log = self.proc.communicate(timeout=3)[1]
        self.assertEqual(self.proc.returncode, code, log)
        return log

    def uart(self):
        self.start()
        for _ in range(3):
            line = self.proc.stderr.readline()
            self.assertTrue(line)
            if b"Using hci9" in line:
                break
        else:
            self.fail("No adapter")
        cfg = termios.tcgetattr(self.slave)
        self.assertEqual(cfg[4:6], [termios.B230400] * 2)
        self.assertTrue(cfg[2] & termios.CRTSCTS)

    def expect(self, data):
        got = b""
        while len(got) < len(data):
            self.assertTrue(select.select([self.master], [], [], 3)[0], got)
            got += os.read(self.master, len(data) - len(got))
        self.assertEqual(got, data)

    def hci(self, cmd, data=b"", status=0):
        self.assertEqual(self.radio.recv(1024), cmd)
        response = complete(cmd, data, status)
        self.radio.send(response)
        return response

    def init(self):
        cmd = bytes.fromhex("01 03 0c 00")
        self.assertEqual(self.radio.recv(1024), cmd)
        self.radio.send(bytes.fromhex("04 01 01 00"))  # stale event during reset
        self.radio.send(complete(cmd))
        self.hci(bytes.fromhex("01 24 0c 03 04 02 40"))

    def test_probe(self):
        self.start("--probe")
        self.assertNotIn(b"Mock power", self.finish())

    def test_busy(self):
        self.start(ACTIVE_LINK="1")
        self.assertNotIn(b"Mock power", self.finish(1))

    def test_claim_failure(self):
        self.start(BUSY_BIND="1")
        self.assertIn(b"Mock power on", self.finish(1))

    def test_legacy_profile_and_core_change(self):
        self.uart()
        self.radio.send(bytes.fromhex("04 01 01 00"))  # before the first QD reset
        os.write(self.master, RESET)
        self.init()
        self.expect(RESET)
        for opcode, actual, expected in [
            (0x1009, "01 02 03 04 05 06", "01 02 03 04 05 06"),
            (0x1005, "fd 03 40 10 00 08 00", "53 01 40 08 00 08 00"),
            (0x1005, "40 00 40 02 00 08 00", "40 00 40 02 00 08 00"),
            (0x1001, "08 b8 75 08 5d 00 98 f0", "01 00 00 01 01 00 00 00"),
            (0x1003, "ff ff ff fe db fd 7b 87", "ff ff 0f 00 00 00 00 00"),
        ]:
            cmd = b"\x01" + opcode.to_bytes(2, "little") + b"\x00"
            os.write(self.master, frame(cmd))
            self.hci(cmd, bytes.fromhex(actual))
            self.expect(frame(complete(cmd, bytes.fromhex(expected))))
        vendor = bytes.fromhex("01 03 fc 05 00 01 00 00 07")
        os.write(self.master, frame(vendor) + RESET)
        self.expect(frame(complete(vendor, status=1)))
        self.init()
        self.expect(RESET)
        self.core.write_text("MENU")
        self.assertIn(b"Mock power on", self.finish())

    def test_reset_error(self):
        self.uart()
        os.write(self.master, RESET)
        self.hci(bytes.fromhex("01 03 0c 00"), status=3)
        self.assertIn(b"Mock power on", self.finish(1))

    def test_invalid_length(self):
        self.uart()
        os.write(self.master, (521).to_bytes(2, "big"))
        log = self.finish(1)
        self.assertIn(b"Invalid CBUS length", log)
        self.assertIn(b"Mock power on", log)

    def test_qemu_acl(self):
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            addr = sock.getsockname()
        self.start("--qemu", str(addr[1]))
        self.assertIn(b"127.0.0.1", self.proc.stderr.readline())
        with socket.create_connection(addr, timeout=3) as phone:
            phone.sendall(RESET)
            self.init()
            self.assertEqual(phone.recv(2, socket.MSG_WAITALL), RESET)
            small = bytes.fromhex("02 23 21 03 00 01 02 03")
            for byte in frame(small):
                phone.sendall(bytes([byte]))
            self.assertEqual(self.radio.recv(256), small)
            data = bytes(range(256)) * 3 + bytes(range(253))
            self.radio.send(bytes.fromhex("02 23 21 fd 03") + data)
            for off in range(0, len(data), 339):
                chunk = data[off : off + 339]
                flags = 0x11 if off else 0x21
                packet = frame(
                    bytes([2, 0x23, flags]) + len(chunk).to_bytes(2, "little") + chunk
                )
                self.assertEqual(phone.recv(len(packet), socket.MSG_WAITALL), packet)
        self.assertIn(b"Mock power on", self.finish())

    def test_signal(self):
        self.uart()
        self.proc.terminate()
        self.assertIn(b"Mock power on", self.finish())

    def test_daemon(self):
        log = self.core.with_name("radio.log")
        self.start("-d", RADIO_LOG=str(log))
        self.child.close()
        self.finish()
        try:
            os.write(self.master, RESET)
            self.init()
            self.expect(RESET)
        finally:
            self.core.write_text("MENU")
        self.assertEqual(self.radio.recv(1), b"")
        self.assertIn("Mock power on", log.read_text())


if __name__ == "__main__":
    unittest.main()
