#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# /// script
# requires-python = ">=3.10"
# dependencies = ["rootcanal==1.13.0"]
# ///
"""Two CBUS clients over real TCP sockets. Run with uv run tools/test_bt_bridge.py."""

import asyncio
import unittest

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
        ready = asyncio.get_running_loop().create_future()
        server = asyncio.create_task(bt_bridge.serve(0, ready))
        self.addCleanup(server.cancel)
        self.port = await asyncio.wait_for(ready, 3)

    async def connect(self):
        client = Client(*await asyncio.open_connection("127.0.0.1", self.port))
        self.addAsyncCleanup(client.writer.wait_closed)
        self.addCleanup(client.writer.close)
        # A reset marker may span reads. The bridge's initialization
        # commands must not generate any extra events on this socket.
        client.writer.write(b"\0")
        await client.writer.drain()
        client.writer.write(b"\0")
        self.assertEqual(await client.receive(), b"")
        client.address = await client.command("09 10")
        self.assertEqual(len(client.address), 6)
        return client

    async def test_reset_and_bad_frames(self):
        phone = await self.connect()
        self.assertEqual(await phone.command("05 10"), bytes.fromhex("53 01 40 08 00 08 00"))
        self.assertEqual(await phone.command("01 10"), bytes.fromhex("01 00 00 01 01 00 00 00"))
        phone.writer.write(frame(b""))
        self.assertEqual(await phone.receive(), b"")
        self.assertEqual(await phone.command("09 10"), phone.address)
        for bad in ("02 09", "00 05 01 00 03 0c 02", "00 06 02 00 00 20 02 00"):
            other = await self.connect()
            with self.assertLogs("bt_bridge", level="WARNING"):
                other.writer.write(bytes.fromhex(bad))
                self.assertEqual(await asyncio.wait_for(other.reader.read(1), 2), b"")
        self.assertEqual(await phone.command("09 10"), phone.address)

    async def test_link(self):
        host = await self.connect()
        guest = await self.connect()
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
