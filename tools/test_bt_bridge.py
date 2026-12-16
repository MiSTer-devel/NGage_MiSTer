#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# /// script
# requires-python = ">=3.10"
# dependencies = ["rootcanal==1.13.0"]
# ///
"""Test the Python bridge, or set NGAGE_BT_BIN to the native Linux executable."""

import asyncio
import contextlib
import os
import socket
import unittest

NATIVE = os.getenv("NGAGE_BT_BIN")
if not NATIVE:
    import bt_bridge


def frame(packet):
    return len(packet).to_bytes(2, "big") + packet


class Client:
    def __init__(self, reader, writer):
        self.reader = reader
        self.writer = writer

    async def read(self):
        length = int.from_bytes(await self.reader.readexactly(2), "big")
        return await self.reader.readexactly(length)

    async def receive(self, prefix=""):
        packet = await asyncio.wait_for(self.read(), 6)
        if not packet.startswith(bytes.fromhex(prefix)):
            raise AssertionError(f"Expected {prefix}, got {packet.hex(' ')}")
        return packet

    async def command(self, opcode, args=b"", *, status=False):
        op = bytes.fromhex(opcode)
        self.writer.write(frame(b"\x01\0" + op + bytes([len(args)]) + args))
        if status:
            return await self.receive("04 00 0f 04 00 01 " + opcode)
        packet = await self.receive("04 00 0e")
        if packet[3:8] != bytes([len(packet) - 4, 1]) + op + b"\0":
            raise AssertionError(f"Command {opcode} failed: {packet.hex(' ')}")
        return packet[8:]


class BridgeTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        if NATIVE:
            with socket.socket() as sock:
                sock.bind(("127.0.0.1", 0))
                self.port = sock.getsockname()[1]
            return
        ready = asyncio.get_running_loop().create_future()
        server = asyncio.create_task(bt_bridge.serve(0, ready))
        self.addCleanup(server.cancel)
        self.port = await asyncio.wait_for(ready, 3)

    async def serial(self, mode, *, menu=False):
        # Exercise both Linux UART endpoints without an FPGA or a second board.
        import termios

        master, slave = os.openpty()
        self.addCleanup(os.close, slave)
        writer = os.fdopen(master, "wb", buffering=0)
        self.addCleanup(writer.close)
        before = termios.tcgetattr(slave)
        proc = await asyncio.create_subprocess_exec(
            NATIVE,
            "-t",
            os.ttyname(slave),
            *(["auto"] if menu else [mode, "127.0.0.1"]),
            str(self.port),
            stderr=asyncio.subprocess.PIPE,
        )

        async def stop():
            if proc.returncode is None:
                proc.terminate()
            try:
                _, log = await asyncio.wait_for(proc.communicate(), 3)
            except asyncio.TimeoutError:  # noqa: UP041 - separate exception on MiSTer Python 3.9
                proc.kill()
                await proc.wait()
                raise
            self.assertEqual(proc.returncode, 0, log)
            self.assertEqual(termios.tcgetattr(slave), before)

        self.addAsyncCleanup(stop)
        line = await asyncio.wait_for(proc.stderr.readline(), 5)
        self.assertIn(b"UART", line)
        settings = termios.tcgetattr(slave)
        self.assertEqual(settings[4:6], [termios.B230400] * 2)
        flags = termios.CREAD | termios.CLOCAL | termios.CRTSCTS
        self.assertEqual(settings[2] & flags, flags)
        reader = asyncio.StreamReader()
        transport, _ = await asyncio.get_running_loop().connect_read_pipe(
            lambda: asyncio.StreamReaderProtocol(reader),
            os.fdopen(os.dup(master), "rb", buffering=0),
        )
        self.addCleanup(transport.close)
        if menu:
            await self.setup_screen(mode, reader, writer)
            line = await asyncio.wait_for(proc.stderr.readline(), 3)
            self.assertIn(b"127.0.0.1" if mode == "host" else b"localhost", line)
            self.assertIn(b"CBUS", await asyncio.wait_for(proc.stderr.readline(), 3))
        return Client(reader, writer)

    async def setup_screen(self, mode, reader, writer):
        async def exchange(key, expected=0xF1):
            if key is not None:
                writer.write(bytes([key]))
            rows = set()
            while True:
                code = (await asyncio.wait_for(reader.readexactly(1), 5))[0]
                if code == 0xF4:  # heartbeat
                    continue
                if not 0x80 <= code <= 0x8F:
                    self.assertEqual(code, expected)
                    return rows
                await asyncio.wait_for(reader.readexactly(256), 3)
                rows.add(code - 0x80)

        host = mode == "host"
        self.assertEqual(await exchange(0xF8 if host else 0xF9), set(range(16)))
        if host:
            # Left wraps to loopback, keeping the test off the physical network.
            await exchange(0xD1)
            await exchange(0xD4)  # gamepad A
        else:
            # Try a blank entry, then type a name after the error.
            await exchange(0x5A)
            self.assertEqual((await exchange(None, 0xF1)), {13})
            await exchange(0xD4)  # type and erase a digit on the pad
            await exchange(0xD5)
            for key in bytes.fromhex("4b 44 21 1c 4b 33 44 1b 2c"):  # localhost
                await exchange(key)
            await exchange(0x5A)  # Enter
        self.assertEqual(await exchange(None, 0xF2), set())

    async def connect(self, client=None):
        if client is None:
            client = Client(*await asyncio.open_connection("127.0.0.1", self.port))
            self.addAsyncCleanup(client.writer.wait_closed)
            self.addCleanup(client.writer.close)
        # A reset marker may span reads. The bridge's initialization
        # commands must not generate any extra events on this socket.
        client.writer.write(b"\0")
        await asyncio.sleep(0)
        client.writer.write(b"\0")
        self.assertEqual(await client.receive(), b"")
        client.address = await client.command("09 10")
        self.assertEqual(len(client.address), 6)
        return client

    async def test_reset_and_bad_frames(self):
        if NATIVE:
            await self.serial("host")
        phone = await self.connect()
        self.assertEqual(
            await phone.command("05 10"), bytes.fromhex("53 01 40 08 00 08 00")
        )
        self.assertEqual(
            await phone.command("01 10"), bytes.fromhex("01 00 00 01 01 00 00 00")
        )
        phone.writer.write(frame(b""))
        self.assertEqual(await phone.receive(), b"")
        self.assertEqual(await phone.command("09 10"), phone.address)
        for bad in ("02 09", "00 05 01 00 03 0c 02", "00 06 02 00 00 20 02 00"):
            other = await self.connect()
            with (
                contextlib.nullcontext()
                if NATIVE
                else self.assertLogs("bt_bridge", level="WARNING")
            ):
                other.writer.write(bytes.fromhex(bad))
                self.assertEqual(await asyncio.wait_for(other.reader.read(1), 2), b"")
        self.assertEqual(await phone.command("09 10"), phone.address)

    async def test_link(self):
        host = await self.connect(await self.serial("host") if NATIVE else None)
        guest = await self.connect(await self.serial("join") if NATIVE else None)
        await self.exercise_link(host, guest)

    @unittest.skipUnless(NATIVE, "requires the Linux executable")
    async def test_menu_link(self):
        host = await self.connect(await self.serial("host", menu=True))
        guest = await self.connect(await self.serial("join", menu=True))
        await self.exercise_link(host, guest)

    async def exercise_link(self, host, guest):
        self.assertNotEqual(host.address, guest.address)
        await host.command("1a 0c", b"\x03")  # page and inquiry scan
        await guest.command("01 04", bytes.fromhex("33 8b 9e 03 01"), status=True)
        found = await guest.receive("04 00 02 0f 01")
        self.assertEqual(found[5:11], host.address)
        self.assertEqual(found[14:17], bytes.fromhex("04 02 40"))  # GameComms
        await guest.receive("04 00 01 01 00")
        await guest.command(
            "05 04", host.address + bytes.fromhex("18 cc 00 00 00 00 01"), status=True
        )
        request = await host.receive("04 00 04 0a")
        self.assertEqual(request[4:10], guest.address)
        await host.command("09 04", guest.address + b"\x01", status=True)
        for phone in (host, guest):
            phone.handle = (await phone.receive("04 00 03 0b 00"))[5:7]

        # One full QD ACL buffer with an L2CAP header.
        payload = bytes.fromhex("4f 01 40 00") + bytes(range(256)) + bytes(range(79))

        def acl(handle):
            flags = int.from_bytes(handle, "little") | 0x2000
            return b"\x02\0" + flags.to_bytes(2, "little") + b"\x53\x01" + payload

        for sender, peer in ((host, guest), (guest, host)):
            sender.writer.write(frame(acl(sender.handle)))
            self.assertEqual(await peer.receive("02 00"), acl(peer.handle))
            credit = await sender.receive("04 00 13 05 01")
            self.assertEqual(credit[5:], sender.handle + b"\x01\x00")

        await guest.command("06 04", guest.handle + b"\x13", status=True)
        for phone in (guest, host):
            event = await phone.receive("04 00 05 04 00")
            self.assertEqual(event[5:7], phone.handle)


if __name__ == "__main__":
    unittest.main()
