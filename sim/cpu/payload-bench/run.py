#!/usr/bin/env python3
"""Check ARM925T payload correctness. Measure performance with QDBench on hardware."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys

import game
import monkey
import sega_scan
import workloads

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
# The Verilator project's own image: published for x86 and ARM hosts, so the
# container is the host's kind. Fetched on first use; the runs are offline.
IMAGE = (ROOT / 'sim/verilator.image').read_text().strip()
CPU = ROOT / 'rtl/cpu'
RTL = [*sorted(CPU.glob('arm925t*.sv')), *sorted(CPU.glob('*.svh')),
       ROOT / 'sim/stubs/altsyncram.sv', ROOT / 'sim/stubs/altdpram.sv', HERE / 'tb.v']
SPMARK = tuple(case['id'] for case in workloads.cases())
GAMES = ('monkey-forward', 'monkey-reverse', *game.LOOPS, 'sega-scan')
JPEG = 'diffuse_m10_8x8_jpeg'
METRICS = {'cycles', 'retire_proxy', 'reads', 'writes', 'lines', 'halfwords'}


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def save(path, data):
    temporary = path.with_suffix('.tmp')
    temporary.write_text(json.dumps(data, indent=2, sort_keys=True) + '\n')
    temporary.replace(path)


def run_command(args, log, check=True):
    args = list(map(str, args))
    with log.open('w') as stream:
        stream.write(json.dumps(args) + '\n')
        stream.flush()
        result = subprocess.run(args, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT)
    if check and result.returncode:
        raise RuntimeError(f'Command failed ({result.returncode}). See {log}')
    return result.returncode


def container_path(path):
    return '/work/' + path.relative_to(ROOT).as_posix()


def hexfile(path, raw):
    raw = bytes(raw) + bytes((-len(raw)) % 4)
    path.write_text(''.join(f'{word:08x}\n' for (word,) in struct.iter_unpack('<I', raw)))


def build_guest(out, name, source, payload):
    stem = out / name
    assembly, obj, elf, binary = (stem.with_suffix(s) for s in ('.S', '.o', '.elf', '.bin'))
    assembly.write_text(source)
    for stage, command in (
        ('assemble', ['arm-none-eabi-gcc', '-c', '-mcpu=arm920t', '-marm', assembly, '-o', obj]),
        ('link', ['arm-none-eabi-ld', '-T', HERE / 'link.ld', obj, '-o', elf]),
        ('objcopy', ['arm-none-eabi-objcopy', '-O', 'binary', elf, binary]),
    ):
        run_command(command, out / f'{name}.{stage}.log')
    table = subprocess.check_output(['arm-none-eabi-nm', elf], text=True)
    symbols = {parts[2]: int(parts[0], 16) for line in table.splitlines()
               if len(parts := line.split()) == 3}
    raw = binary.read_bytes()
    if len(raw) > 0x40000 or symbols['body_end'] <= symbols['body_begin']:
        raise ValueError(f'Invalid guest layout for {name}')
    code = payload(symbols)
    hexfile(out / f'{name}.hex', raw)
    hexfile(out / f'{name}-payload.hex', code)
    return dict(name=name, program_sha256=sha(raw), payload_sha256=sha(code),
                begin_pc=symbols['body_begin'], end_pc=symbols['body_end'])


def prepare(out, selected, rom, spmark_dir, fixtures, jpeg_path):
    euser = rom[0x300000:0x400000]
    fbs = rom[0x500000:0x600000]
    for name, raw in (('euser', euser), ('fbs', fbs), ('empty', bytes(4))):
        hexfile(out / f'{name}.hex', raw)
    prepared = {}

    def add(case, oracle, assembly, payload, firmware='empty',
            payload_base=0x10000000, helper_base=0x50300000):
        variants = [build_guest(out, case['id'] + ('-wrong' if bad else ''), assembly(bad), payload)
                    for bad in (False, True)]
        prepared[case['id']] = (case, oracle, variants, firmware, payload_base, helper_base)

    payloads = {}
    for case in workloads.cases():
        if case['id'] not in selected:
            continue
        from oracle import verify
        module = case['module']
        if module not in payloads:
            code = workloads.image(spmark_dir / module)
            if module == 'libGLES_CM.dll':
                iat, ordinal, target = 0x199a0, 1514, 0x503a2f6c
                export = 0x3cab7c + (ordinal - 1) * 4
                if (struct.unpack_from('<I', code, iat)[0] != ordinal or
                        struct.unpack_from('<I', rom, export)[0] != target):
                    raise ValueError('GLES signed divide import differs')
                struct.pack_into('<I', code, iat, target)
            payloads[module] = code
        code = payloads[module]
        add(case, verify(case, code, euser), lambda bad: workloads.assembly(case, bad),
            lambda symbols: code, 'euser')

    if selected.intersection(GAMES[:2]):
        code = monkey.extract(fixtures / 'super_monkey_ball/local/SuperMonkeyBall.app')
        for pattern in ('forward', 'reverse'):
            name = 'monkey-' + pattern
            if name not in selected:
                continue
            case = dict(id=name, operations=monkey.PIXELS, unit='pixels', warmups=2, samples=5)
            inputs = monkey.fixture(pattern)

            def monkey_assembly(bad):
                return monkey.assembly(inputs, bad).replace(' mov lr,pc\n bx r12', '''
.global body_begin
body_begin:
 nop
 mov lr,pc
 bx r12
.global body_end
body_end:
 nop''')

            add(case, monkey.oracle(code, inputs), monkey_assembly,
                lambda symbols: bytes(monkey.ENTRY) + code + struct.pack('<I', 0xe12fff1e))

    game_images = {}
    for name, (title, entry, last) in game.LOOPS.items():
        if name not in selected:
            continue
        if title not in game_images:
            game_images[title] = game.image(title, fixtures)
        code = game_images[title][entry:last+4]
        case = game.fixture(name)
        add(case, game.verify(case, code, entry, last),
            lambda bad: game.assembly(case, entry, bad, workloads.assembly),
            lambda symbols: bytes(entry) + code + struct.pack('<II', 0xe51ff004, symbols['loop_return']))

    if 'sega-scan' in selected:
        case, code = sega_scan.fixture(rom, fixtures)
        add(case, sega_scan.verify(case, code, fbs),
            lambda bad: sega_scan.assembly(case, bad, workloads.assembly),
            lambda symbols: sega_scan.payload(code, symbols), 'fbs', helper_base=sega_scan.FBS_BASE)

    if JPEG in selected:
        import jpeg_workload
        case = jpeg_workload.make(jpeg_path)
        oracle = jpeg_workload.oracle(case, rom)
        pcs = {int(pc, 16): count for pc, count in oracle['pcs'].items()}
        suffixes = {}
        for pc, count in pcs.items():
            first, second = struct.unpack_from('<HH', rom, pc - 0x50000000)
            if first & 0xf800 == 0xf000 and second & 0xf800 == 0xf800:
                suffixes[pc+2] = count
        oracle['thumb_bl_suffixes'] = {hex(pc): count for pc, count in suffixes.items()}
        base = jpeg_workload.BASE
        oracle['payload_instructions'] = sum(count for pc, count in pcs.items() if base <= pc < base + 0x100000)
        oracle['helper_instructions'] = sum(count for pc, count in pcs.items() if 0x50300000 <= pc < 0x50400000)

        def jpeg_assembly(bad):
            return workloads.assembly(case, bad, payload_base=base).replace(
                'ldr r0,=0x10000c0e', 'ldr r0,=0x50500c0e').replace(
                'str r0,[r4,#0x400]', 'ldr r5,=0x1414\n str r0,[r4,r5]')

        add(case, oracle, jpeg_assembly, lambda symbols: fbs, 'euser', base)
    return prepared


def records(log, label):
    return [{key: int(value) for key, value in re.findall(r'(\w+)=(-?\d+)', line)}
            for line in log.splitlines() if line.startswith(label + ' ')]


def observation(log, case, oracle):
    count = case['warmups'] + case['samples']
    windows, terminal = records(log, 'WINDOW'), records(log, 'RESULT')
    if len(windows) != count or len(terminal) != 1 or terminal[0].get('windows') != count:
        raise ValueError('Missing cycle windows or checked completion')
    total = terminal[0]
    for index, window in enumerate(windows):
        if (set(window) != METRICS | {'index'} or window['index'] != index or
                window['cycles'] <= 0 or any(window[key] < 0 for key in METRICS)):
            raise ValueError('Invalid cycle window counters')
    if set(total) != (METRICS - {'retire_proxy'}) | {'windows'} or any(
            total[key] < sum(window[key] for window in windows) for key in METRICS - {'retire_proxy'}):
        raise ValueError('Invalid whole-run counters')

    name = case['id']
    expected_payload = oracle.get('payload_instructions', oracle.get('instructions'))
    expected_helper = oracle.get('helper_instructions', 0)
    suffixes = {int(pc, 16): n for pc, n in oracle.get('thumb_bl_suffixes', {}).items()}
    if name in GAMES:
        expected_payload += 1  # return shim after the unmodified loop
        expected_helper += sum(suffixes.values())
    if name == JPEG:
        expected_payload += sum(suffixes.values())
        predicted = Counter({int(pc, 16): n for pc, n in oracle['pcs'].items()
                             if 0x50500000 <= int(pc, 16) < 0x50600000}) + Counter(suffixes)
        actual = Counter(int(pc, 16) for pc in re.findall(r'^TRACE_RET pc=([0-9a-f]+)$', log, re.M))
        if actual != predicted:
            raise ValueError('JPEG retirement histogram differs from the original-code oracle')
    payload = records(log, 'PAYLOAD_WINDOW')
    expected = [dict(index=i, payload_retire_proxy=expected_payload, helper_retire_proxy=expected_helper)
                for i in range(count)]
    if payload != expected:
        raise ValueError('Payload/helper retirement counts differ from the original-code oracle')
    traffic, drain = records(log, 'TRAFFIC'), records(log, 'DRAIN')
    if [row['index'] for row in traffic] != list(range(count)):
        raise ValueError('Missing traffic counters')
    return dict(windows=windows, total=total, payload_windows=payload, traffic=traffic, drain=drain)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--list', action='store_true', help='list available workload IDs and exit')
    parser.add_argument('--name', help='unique output name under build/cpu-payload')
    parser.add_argument('--rom', type=Path, help='local decoded NEM-4 factory core.bin')
    parser.add_argument('--spmark-dir', type=Path, help='local SPMark DLLs and TEST.JPG')
    parser.add_argument('--fixtures', type=Path, help='root of the three local game fixture directories')
    parser.add_argument('--case', choices=(*SPMARK, *GAMES, JPEG), action='append')
    parser.add_argument('--profile', metavar='I:D', action='append', help='extra waits (defaults to 0:0 and 2:9)')
    parser.add_argument('--jobs', type=int, choices=range(1, 4), default=2)
    args = parser.parse_args()
    if args.list:
        print('\n'.join((*SPMARK, *GAMES, JPEG)))
        return
    if not __debug__:
        parser.error('Python assertions must be enabled for the original-code oracles')
    if not args.name or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.-]{0,63}', args.name):
        parser.error('provide a unique --name using letters, digits, dot, underscore or hyphen')
    selected = set(args.case or (*SPMARK, *GAMES, JPEG))
    if not args.rom or (selected.intersection((*SPMARK, JPEG)) and not args.spmark_dir) or (
            selected.intersection(GAMES) and not args.fixtures):
        parser.error('provide --rom, --spmark-dir for SPMark/GLES/JPEG, and --fixtures for game workloads')
    profiles = args.profile or ['0:0', '2:9']
    if (len(set(profiles)) != len(profiles) or
            any(not re.fullmatch(r'(0|[1-9]\d{0,2}):(0|[1-9]\d{0,2})', p) for p in profiles)):
        parser.error('use unique I:D profiles with waits from 0 to 999')
    out = ROOT / 'build/cpu-payload' / args.name
    out.mkdir(parents=True, exist_ok=False)
    result = dict(status='INCOMPLETE', rows=[], qualification=[])
    save(out / 'result.json', result)
    try:
        rom = args.rom.read_bytes()
        if sha(rom) != workloads.ROM_SHA:
            raise ValueError('ROM does not match the qualified decoded factory image')
        prepared = prepare(out, selected, rom, args.spmark_dir, args.fixtures,
                           args.spmark_dir / 'TEST.JPG' if args.spmark_dir else None)
        assert prepared.keys() == selected
        print('Original-code oracles passed. Compiling the ARM925T model.', flush=True)
        inspect = ['docker', 'image', 'inspect', IMAGE, '--format', '{{.Id}}']
        if subprocess.run(inspect, capture_output=True).returncode:
            print(f'Fetching the Docker image {IMAGE}.', flush=True)
            subprocess.run(['docker', 'pull', IMAGE], check=True)
        image_id = subprocess.check_output(inspect, text=True).strip()
        inputs = {}
        for path in RTL:
            relative = path.relative_to(ROOT)
            target = out / 'source' / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            data = path.read_bytes()
            target.write_bytes(data)
            inputs[str(relative)] = sha(data)
        docker = ['docker', 'run', '--rm', '--pull=never', '--network', 'none',
                  '--ulimit', 'core=0',
                  '-v', str(ROOT) + ':/work', '-w', '/work', '--entrypoint']
        obj = container_path(out / 'obj')
        run_command(docker + ['verilator', image_id, '--binary', '--timing', '--assert',
                              '-j', str(args.jobs), '-Wno-fatal', '-Wno-lint',
                              '--top-module', 'bench', '--Mdir', obj,
                              '-I' + container_path(out / 'source/rtl/cpu')] +
                    [container_path(out / 'source' / name) for name in inputs if not name.endswith('.svh')], out / 'build.log')
        result['manifest'] = dict(
            format='arm925t-payload-check-v3', commit=subprocess.check_output(
                ['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip(), source_sha256=inputs,
            driver_sha256={path.name: sha(path.read_bytes()) for path in sorted(HERE.glob('*.py'))},
            rom_sha256=sha(rom), image_id=image_id,
            executable_sha256=sha((out / 'obj/Vbench').read_bytes()),
            programs={name: data[2] for name, data in prepared.items()},
            oracles={name: data[1] for name, data in prepared.items()})
        save(out / 'result.json', result)
        for name, (case, oracle, guests, firmware, base, helper) in prepared.items():
            for profile in profiles:
                iw, dw = profile.split(':')
                for repeat, guest in enumerate((guests[0], guests[0], guests[1])):
                    guest_name = guest['name']
                    log = out / f'{name}-{iw}-{dw}-{repeat}.log'
                    command = docker + [obj + '/Vbench', image_id,
                        '+program=' + container_path(out / f'{guest_name}.hex'),
                        '+payload=' + container_path(out / f'{guest_name}-payload.hex'),
                        '+firmware=' + container_path(out / f'{firmware}.hex'),
                        f'+begin_pc={guest["begin_pc"]:x}', f'+end_pc={guest["end_pc"]:x}',
                        f'+payload_base={base:x}', f'+helper_base={helper:x}',
                        f'+i_wait={iw}', f'+d_wait={dw}', '+max_cycles=90000000']
                    if name == JPEG:
                        command.append('+compare_trace=1')
                    code = run_command(command, log, check=False)
                    contents = log.read_text()
                    if repeat == 2:
                        if not code or 'guest result check failed' not in contents:
                            raise ValueError(f'Wrong-output control did not fail as expected. See {log}')
                    else:
                        if code:
                            raise RuntimeError(f'Simulation exited {code}. See {log}')
                        measured = observation(contents, case, oracle)
                        if repeat == 0:
                            first = measured
                        elif measured != first:
                            raise ValueError(f'Repeated measurements differ. See {log}')
                result['rows'].append(dict(case=name, profile=profile,
                                           operations=case['operations'], unit=case['unit'], **first))
                result['qualification'].append(dict(case=name, profile=profile,
                                                    identical_runs=2, wrong_output_rejected=True))
                save(out / 'result.json', result)
                print(f'PASS {name:24} I:D waits {profile}', flush=True)
        shutil.rmtree(out / 'obj')
        result['status'] = 'PASS'
        save(out / 'result.json', result)
        print(f'PASS {out / "result.json"}')
    except Exception as exc:
        result.update(status='FAIL', error=str(exc))
        save(out / 'result.json', result)
        raise


if __name__ == '__main__':
    try:
        main()
    except (OSError, RuntimeError, ValueError, AssertionError, subprocess.CalledProcessError) as exc:
        sys.exit(f'FAIL {exc}')
