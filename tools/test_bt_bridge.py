#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Test the MiSTer executable using pseudo-terminals on a private test network."""

import asyncio
import ctypes
import os
import socket
import subprocess
import unittest

HOST = "192.0.2.10"
BRIDGE = os.getenv("NGAGE_BT_BIN", "./ngage-bt")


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
    def setUp(self):
        # Host only offers non-loopback addresses. Isolate the test process
        # before adding an interface or allowing the executable to listen.
        if ctypes.CDLL(None, use_errno=True).unshare(0x40000000):  # CLONE_NEWNET
            err = ctypes.get_errno()
            raise OSError(err, os.strerror(err))
        subprocess.run(["ip", "link", "set", "lo", "up"], check=True)
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            self.port = sock.getsockname()[1]

    def add_network(self):
        for args in (
            "tuntap add mode tap dev test0",
            "link set test0 up",
            f"addr add {HOST}/24 dev test0",
            "addr add 198.51.100.23/24 dev test0",
        ):
            subprocess.run(["ip", *args.split()], check=True)

    async def serial(self, mode):
        # Exercise both Linux UART endpoints without an FPGA or a second board.
        import termios

        master, slave = os.openpty()
        self.addCleanup(os.close, slave)
        writer = os.fdopen(master, "wb", buffering=0)
        self.addCleanup(writer.close)
        before = termios.tcgetattr(slave)
        proc = await asyncio.create_subprocess_exec(
            BRIDGE,
            "-t",
            os.ttyname(slave),
            "auto",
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
        await self.setup_screen(mode, reader, writer)
        if mode == "offline":
            self.assertEqual(await asyncio.wait_for(proc.wait(), 3), 0)
            return
        line = await asyncio.wait_for(proc.stderr.readline(), 3)
        address = "localhost" if mode == "localhost" else HOST
        self.assertIn(address.encode(), line)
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

        host = mode in ("host", "offline")
        self.assertEqual(await exchange(0xF8 if host else 0xF9), set(range(16)))
        if mode == "offline":
            for key in (0xD1, 0xD0, 0xD4, 0x5A):
                self.assertEqual(await exchange(key), set())
            self.assertEqual(await exchange(0xD5, 0xF3), set())
            return
        if host:
            self.assertEqual(await exchange(0xD1), {4})  # left to second IP
            self.assertEqual(await exchange(0xD0), {4})  # right to first IP
            await exchange(0xD4)  # A confirms
        else:
            await exchange(0x5A)  # submit a blank address, then correct it
            self.assertEqual(await exchange(None), {13})
            await exchange(0xD4)  # type and erase a digit on the pad
            await exchange(0xD5)
            keys = (
                "4b 44 21 1c 4b 33 44 1b 2c"
                if mode == "localhost"
                else "16 46 1e 49 45 49 1e 49 16 45"
            )
            for key in bytes.fromhex(keys):
                await exchange(key)
            await exchange(0x5A)  # Enter
        self.assertEqual(await exchange(None, 0xF2), set())

    async def connect(self, client=None):
        if client is None:
            client = Client(*await asyncio.open_connection(HOST, self.port))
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
        self.add_network()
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
            other.writer.write(bytes.fromhex(bad))
            self.assertEqual(await asyncio.wait_for(other.reader.read(1), 2), b"")
        self.assertEqual(await phone.command("09 10"), phone.address)

    async def test_no_network(self):
        await self.serial("offline")

    async def test_join_hostname(self):
        listener = socket.socket()
        self.addCleanup(listener.close)
        listener.bind(("127.0.0.1", self.port))
        listener.listen()
        await self.serial("localhost")

    async def test_menu_link(self):
        self.add_network()
        host = await self.connect(await self.serial("host"))
        guest = await self.connect(await self.serial("join"))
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
