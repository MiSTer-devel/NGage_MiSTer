#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# /// script
# requires-python = ">=3.10"
# dependencies = ["rootcanal==1.13.0"]
# ///
"""Share a virtual Bluetooth Classic radio environment between N-Gage QDs.

Run with uv run tools/bt_bridge.py. See docs/BLUETOOTH.md for tunnelling
and the CBUS framing. Only trusted players should have access to this port.
"""

import argparse
import asyncio
import ctypes as C
import itertools
import logging

from rootcanal.binaries import get_package_binary_resource_path

log = logging.getLogger("bt_bridge")

# The wheel's high-level controller lacks a raw ACL sender. Bind the C API
# (model/controller/ffi.h) directly. No RootCanal test or PHY listeners.
rc = C.CDLL(get_package_binary_resource_path("librootcanal_ffi.so"))
ptr, size, integer = C.c_void_p, C.c_size_t, C.c_int
Hci = C.CFUNCTYPE(None, ptr, integer, ptr, size)
Radio = C.CFUNCTYPE(None, ptr, ptr, size, integer, integer)
Invalid = C.CFUNCTYPE(None, ptr, integer, C.c_char_p, ptr, size)
Log = C.CFUNCTYPE(None, integer, C.c_char_p, integer, C.c_char_p)
rc.ffi_controller_new.argtypes = [ptr, Hci, Radio, Invalid, ptr, ptr, ptr, size]
rc.ffi_controller_new.restype = ptr
rc.ffi_controller_receive_hci.argtypes = [ptr, integer, ptr, size]
rc.ffi_controller_receive_ll.argtypes = [ptr, ptr, size, integer, integer]
rc.ffi_controller_tick.argtypes = [ptr]
rc.ffi_controller_delete.argtypes = [ptr]
rc.ffi_set_log_callback.argtypes = [Log]
for fn in (
    rc.ffi_controller_receive_hci,
    rc.ffi_controller_receive_ll,
    rc.ffi_controller_tick,
    rc.ffi_controller_delete,
    rc.ffi_set_log_callback,
):
    fn.restype = None


@Log
def log_native(level, file, line, message):
    log.log(
        logging.WARNING if level >= 2 else logging.DEBUG,
        "%s:%d %s",
        file.decode(),
        line,
        message.decode(errors="replace"),
    )


rc.ffi_set_log_callback(log_native)

CMD, ACL, EVT = 1, 2, 4
BR_EDR = 1
MAX_PACKET = 520
# Keep the QD's HCI 1.1 view. RootCanal advertises newer features and
# 1023-byte ACL payloads which would overflow the phone's CBUS buffer.
FEATURES = bytes.fromhex("ff ff 0f 00 00 00 00 00")
VERSION = bytes.fromhex("01 00 00 01 01 00 00 00")
LOCAL = {
    0x1001: VERSION,
    0x1003: FEATURES,
    0x1005: bytes.fromhex("53 01 40 08 00 08 00"),
}


class Phone:
    def __init__(self, number, writer, peers):
        self.address = number.to_bytes(3, "little") + b"\x57\x60\x00"
        self.writer = writer
        self.peers = peers
        self.controller = None
        self.resetting = False
        self.generation = 0
        # Keep the native callbacks alive for the controller's whole lifetime.
        self.callbacks = Hci(self.receive), Radio(self.radio), Invalid(self.invalid)

    def close(self):
        if self.controller:
            rc.ffi_controller_delete(self.controller)
            self.controller = None

    def reset(self):
        self.close()
        self.generation += 1
        # configuration.proto Controller.strict = false
        self.controller = rc.ffi_controller_new(
            self.address, *self.callbacks, None, None, b"\x20\x00", 2
        )
        if not self.controller:
            raise ValueError("failed to create controller")
        log.debug("%s reset", self.address[::-1].hex(":"))
        self.resetting = True
        rc.ffi_controller_receive_hci(self.controller, CMD, b"\x03\x0c\x00", 3)
        # GameComms filters for telephony / phone / cellular. The QD
        # firmware never writes the device class during initialization.
        rc.ffi_controller_receive_hci(self.controller, CMD, b"\x24\x0c\x03\x04\x02\x40", 6)
        self.resetting = False
        self.send(b"")

    def invalid(self, cookie, reason, message, data, length):
        log.warning("Invalid controller packet: %s", message.decode(errors="replace"))
        self.writer.close()

    def radio(self, cookie, data, length, phy, power):
        # Deliver outside the native callback. Do not reenter a controller,
        # or deliver packets queued before a reset to its replacement.
        if phy == BR_EDR:
            packet = C.string_at(data, length)
            for peer in self.peers:
                if peer is not self and peer.controller:
                    asyncio.get_running_loop().call_soon(peer.deliver, peer.generation, packet)

    def deliver(self, generation, packet):
        if self.controller and self.generation == generation:
            rc.ffi_controller_receive_ll(self.controller, packet, len(packet), BR_EDR, -45)

    def receive(self, cookie, kind, data, length):
        if self.resetting or kind not in (ACL, EVT):
            return
        body = C.string_at(data, length)
        if kind == EVT:
            if body[:2] == b"\x0c\x08" and body[2] == 0:  # remote version
                body = body[:5] + VERSION[3:]
            elif body[:2] == b"\x0b\x0b" and body[2] == 0:  # remote features
                body = body[:5] + FEATURES
        self.send(bytes((kind, 0)) + body)

    def send(self, packet):
        if len(packet) > MAX_PACKET or self.writer.transport.get_write_buffer_size() > 65536:
            log.warning("Bluetooth receive buffer overflow")
            self.writer.close()
            return
        if packet and log.isEnabledFor(logging.DEBUG):
            log.debug("%s HCI> %s", self.address[::-1].hex(":"), packet.hex(" "))
        self.writer.write(len(packet).to_bytes(2, "big") + packet)

    def transmit(self, packet):
        if log.isEnabledFor(logging.DEBUG):
            log.debug("%s HCI< %s", self.address[::-1].hex(":"), packet.hex(" "))
        kind, pad = packet[:2]
        body = packet[2:]
        if pad or not self.controller:
            raise ValueError("missing reset or bad CBUS prefix")
        if kind == CMD:
            if len(body) < 3 or len(body) != 3 + body[2]:
                raise ValueError("invalid HCI command length")
            op = int.from_bytes(body[:2], "little")
            if op in LOCAL and body[2] == 0:
                result = LOCAL[op]
                self.send(bytes((EVT, 0, 14, 4 + len(result), 1)) + body[:2] + b"\0" + result)
                return
        elif kind == ACL:
            if len(body) < 4 or len(body) != 4 + int.from_bytes(body[2:4], "little"):
                raise ValueError("invalid ACL length")
        else:
            raise ValueError(f"unsupported HCI packet type {kind}")
        rc.ffi_controller_receive_hci(self.controller, kind, body, len(body))


async def serve(port, ready=None):
    peers = set()
    numbers = itertools.count(1)

    async def connect(reader, writer):
        phone = Phone(next(numbers), writer, peers)
        peers.add(phone)
        address = phone.address[::-1].hex(":")
        log.info("%s connected", address)
        try:
            while True:
                length = int.from_bytes(await reader.readexactly(2), "big")
                if length == 0:
                    phone.reset()
                elif 5 <= length <= MAX_PACKET:
                    phone.transmit(await reader.readexactly(length))
                else:
                    raise ValueError(f"invalid CBUS length {length}")
                await writer.drain()
        except (asyncio.IncompleteReadError, ConnectionError):
            pass
        except ValueError as exc:
            log.warning("%s: %s", address, exc)
        finally:
            peers.remove(phone)
            phone.close()
            writer.close()
            log.info("%s disconnected", address)

    async with await asyncio.start_server(connect, "127.0.0.1", port) as server:
        port = server.sockets[0].getsockname()[1]
        log.info("Listening on 127.0.0.1:%d", port)
        if ready is not None:
            ready.set_result(port)
        while True:
            await asyncio.sleep(0.005)
            for phone in peers:
                if phone.controller:
                    rc.ffi_controller_tick(phone.controller)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=6405)
    parser.add_argument("-v", "--verbose", action="store_true")
    args = parser.parse_args()
    logging.basicConfig(level=logging.DEBUG if args.verbose else logging.INFO)
    try:
        asyncio.run(serve(args.port))
    except KeyboardInterrupt:
        pass
