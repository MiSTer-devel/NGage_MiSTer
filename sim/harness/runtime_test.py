# SPDX-License-Identifier: GPL-2.0-or-later
"""Check the read-only reader against dbg_runtime's simulated DDR writes."""
import json
from pathlib import Path
from unittest.mock import patch
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'tools'))
from ngage_runtime_diag import Reader
import mister_trace


def select(events, kind):
    return [e for e in events if e['type'] == kind]


memory = bytearray(Path('sample.bin').read_bytes())
reader = Reader(memory)
events = reader.poll()
assert not reader.poll()
assert select(events, 'session')[0]['session'] == 42
assert [(e['text'], e['generation']) for e in select(events, 'text')] == [('xB', 0), ('ABC\n', 1)]
# The plain-text command consumes the same events as the live JSONL log.
with patch('mister_trace.subprocess.run') as ssh:
    ssh.return_value.stdout = b'\n'.join(json.dumps(e).encode() for e in events)
    mister_trace.fetch_sti('sample.txt', 'test')
    assert Path('sample.txt').read_bytes() == b'xBABC\n'
    assert ssh.call_args[1]['input'] == (Path(__file__).resolve().parents[2] /
                                         'tools/ngage_runtime_diag.py').read_bytes()
with patch('mister_trace.devmem_words', side_effect=[[4], [0x54534554]]):
    mister_trace.fetch_sti('legacy.txt', 'test', legacy=True)
    assert Path('legacy.txt').read_bytes() == b'TEST'

snap, = select(events, 'snapshot')
assert snap['sequence'] == 2 and snap['reset_generation'] == 1
assert snap['values']['retired'] == snap['values']['bus_beats'] == 24
assert snap['first_exception']['wb_pc'] == 0x2014
assert snap['panic'] == dict(valid_mask=7, words=(10, 11, 12))
assert [p['wb_pc'] for p in snap['recent_pc']] == [0x2008 + 4*i for i in range(8, 24)]
assert [b['data'] for b in snap['recent_bus']] == list(range(18, 34))

# Invalidate the latest snapshot and text record. The previous snapshot
# remains readable and the reader retries the text when its seal returns.
memory[0xF3F8] ^= 1
memory[0x158] ^= 1
retry = Reader(memory)
events = retry.poll()
assert select(events, 'snapshot')[0]['sequence'] == 1
assert len(select(events, 'text')) == 1
memory[0x158] ^= 1
assert select(retry.poll(), 'text')[0]['sequence'] == 2

memory[:] = Path('wrap.bin').read_bytes()
events = reader.poll()
assert select(events, 'producer_drops')[0]['total'] > 0
text = select(events, 'text')
assert len(text) == 1024
assert select(events, 'reader_gap')[0]['missed'] == text[0]['sequence'] - 3
assert [int.from_bytes(bytes.fromhex(t['raw_hex']), 'little') for t in text] == list(range(76, 1100))
memory[:] = Path('reload.bin').read_bytes()
events = reader.poll()
assert select(events, 'session')[0]['session'] == 43
assert not select(events, 'text') and not select(events, 'snapshot')
print('DDR recorder and reader checks passed')
