#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Read N-Gage DDR runtime diagnostics as JSON Lines.

ssh root@MISTER 'python3 - --follow' < tools/ngage_runtime_diag.py
Offline: --file dump.bin (64 KiB from physical address 0x331f0000).
"""
import argparse
import json
import mmap
import os
import struct
import sys
import time

BASE, SIZE = 0x331F0000, 65536
MAGIC, MASK = 0x3354474E, 0xFFFFFFFF
CAPACITY = 1024


def snapshot(raw):
    w = struct.unpack_from('<128I', raw)
    meta = w[26]
    flags = w[14]
    names = ('cs0_loaded cs1_loaded reset irq fiq wfi nem4 mmc_active '
             'pmm_present c_present pmm_active c_active').split()
    values = dict(zip(('fetch_pc wb_pc cpsr retired bus_beats current_wait max_wait '
                       'errors dropped status irq_sources irq_mask fiq_mask keys').split(), w[5:19]))
    values.update({name: bool(flags & (1 << bit)) for bit, name in enumerate(names)})
    values.update(pmm_note=(flags >> 12) & 3, c_note=(flags >> 14) & 3, stall=flags >> 16,
                  bus_address=w[28], bus_data=w[29], bus_flags=w[30])

    def indices(pointer, used):
        return [(pointer - i) % 16 for i in range(min(used, 16), 0, -1)]

    pcs = [dict(wb_pc=w[i], cpsr=w[i+1])
           for i in (32 + 2*j for j in indices(meta >> 8, (meta >> 16) & 255))]
    bus = []
    for j in indices(meta >> 12, meta >> 24):
        addr, data, bits = w[64 + 4*j:67 + 4*j]
        bus.append(dict(address=addr, data=data, select=bits & 15,
                        write=bool(bits & 16), error=bool(bits & 32)))
    event = dict(type='snapshot', sequence=w[0], session=w[1], cycle=w[2], clock_hz=w[3],
                 reset_generation=w[4], values=values, recent_pc=pcs, recent_bus=bus)
    if meta & 7:
        event['first_exception'] = dict(flags=meta & 7, wb_pc=w[19], cpsr=w[20],
                                        cycle=w[21], sampled_bus_address=w[22])
    if meta & 56:
        event['panic'] = dict(valid_mask=(meta >> 3) & 7, words=w[23:26])
    return event


class Reader:
    def __init__(self, memory):
        self.memory = memory
        self.session = self.last_snapshot = self.drops = None
        self.last_text = 0

    def sealed(self, offset, size, session):
        end = offset + size
        before = self.memory[end-8:end]
        raw = self.memory[offset:end]
        seq, owner = struct.unpack_from('<II', raw)
        seal = struct.pack('<II', seq, seq ^ MASK)
        if owner == session and before == raw[-8:] == self.memory[end-8:end] == seal:
            return raw
        return None

    def poll(self):
        header = self.memory[:16]
        magic, session, head, drops = struct.unpack('<4I', header)
        if magic != MAGIC:
            return []
        events = []
        new = session != self.session
        last = 0 if new else self.last_text
        previous = None if new else self.last_snapshot
        if new:
            events.append(dict(type='session', session=session, capacity=CAPACITY))
        if new or drops != self.drops:
            events.append(dict(type='producer_drops', total=drops))

        # Read only unseen slots. A writer overtaking the reader invalidates
        # the oldest slot first. Retry on the next poll before reporting loss.
        available = (head - last) & MASK
        if available > CAPACITY:
            events.append(dict(type='reader_gap', missed=available - CAPACITY))
            last = (head - CAPACITY) & MASK
        while last != head:
            seq = (last + 1) & MASK
            raw = self.sealed(0x100 + (seq % CAPACITY) * 32, 32, session)
            if not raw or struct.unpack_from('<I', raw)[0] != seq:
                break
            cycle, generation, data, lanes = struct.unpack_from('<4I', raw, 8)
            payload = bytes((data >> (8*i)) & 255 for i in range(4) if lanes & (1 << i))
            events.append(dict(type='text', sequence=seq, cycle=cycle, generation=generation,
                               text=payload.decode('utf-8', 'replace'), raw_hex=payload.hex()))
            last = seq

        latest = None
        for offset in (0xF000, 0xF400):
            raw = self.sealed(offset, 1024, session)
            if raw:
                seq = struct.unpack_from('<I', raw)[0]
                if previous is None or 0 < ((seq - previous) & MASK) < 0x80000000:
                    latest, previous = raw, seq
        if latest:
            events.append(snapshot(latest))
        if self.memory[:8] != header[:8]:
            return []  # core reloaded while reading
        self.session, self.last_text = session, last
        self.last_snapshot, self.drops = previous, drops
        return events


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--file', help='64 KiB offline dump instead of /dev/mem')
    parser.add_argument('--follow', action='store_true')
    parser.add_argument('--interval', type=float, default=0.02)
    args = parser.parse_args()
    if args.interval < 0.01:
        parser.error('interval must be at least 0.01 seconds')
    fd = os.open(args.file or '/dev/mem', os.O_RDONLY | (0 if args.file else os.O_SYNC))
    try:
        with mmap.mmap(fd, SIZE, access=mmap.ACCESS_READ, offset=0 if args.file else BASE) as memory:
            reader = Reader(memory)
            first = True
            while True:
                events = reader.poll()
                for event in events:
                    print(json.dumps(event))
                sys.stdout.flush()
                if first and not events:
                    print('No DDR debugger header found. Check build-info.txt.', file=sys.stderr)
                first = False
                if not args.follow:
                    return 0 if events else 2
                time.sleep(args.interval)
    finally:
        os.close(fd)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        pass
    except (OSError, ValueError) as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(2)
