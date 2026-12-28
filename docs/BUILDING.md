# Building and testing

Run commands from the repository root. Only the [firmware tests](#boot-the-firmware)
and [application benchmarks](PROGRESS-LOG.md) need files from a phone or game.

## Build the core

Open [NGage.qpf](../NGage.qpf) in Quartus Prime Lite 17.0.2 and compile,
or run these commands from a Quartus shell.

```sh
quartus_sh --flow compile NGage
quartus_sta -t tools/report_timing.tcl
```

Quartus writes `output_files/NGage.rbf`. Check `build/timing-corners.tsv`
for negative slack at any corner.

The [December 27 release](../releases/NGage_20261227.rbf?raw=true) met
104 MHz with fitter seed 5. The native SystemVerilog build on `main` met
104 MHz with seed 30. [NGage.qsf](../NGage.qsf) sets the default seed
for the Bluetooth build.
To reproduce a fit, keep the Quartus version, sources, seed and
[menu version](../rtl/version.vh) fixed. Even a different date in the
menu can change placement.

### Other ways to build

- Pull requests that change build inputs use seeds 1–10. MiSTer-devel
  shares its runners, so a run there builds one seed at a time. For a
  larger sweep, run the workflow in a fork, which uses the runners of its
  own account. For branches in this repository, add
  `<!-- quartus-seeds=10x4 -->` to the PR description for automatic
  retries. If no build meets timing, CI tries seeds 11–20, then 21–30,
  then 31–40. It stops after the first batch with a
  `timing-met` RBF. One table links all attempted seeds to their reports
  and cores. Editing the description alone does not start a build.
- In **Actions → CI Build → Run workflow**, leave `seed` blank for the
  project default or enter a list such as `7,13,50`. Download the
  `timing-met` artifact and check `build-info.txt`. A setup violation
  produces a warning. Hold, recovery and removal violations fail the job.
  The [workflow](../.github/workflows/ci_build.yml) can upload an RBF
  even when timing fails.
- For a Linux host with Docker, run
  `BUILD_HOST=myserver BUILD_DIR=dev/mister/ngage-build ./build.sh`.
  Use a dedicated directory. [The script](../build.sh) runs
  `rsync --delete` there and fetches the RBF and reports over SSH.

### Debugger

Check **enable_debugger** in **Actions → CI Build → Run workflow**.
For local builds, uncomment the following line in `NGage.qsf` before
compiling. Leave it commented for a release build.

```tcl
set_global_assignment -name VERILOG_MACRO "NGAGE_DEBUG=1"
```

This single compile-time flag enables the overlay, counters, exception
trace, firmware text and periodic snapshots. The checkbox defaults to
off and pull request builds leave it off. A diagnostic artifact starts
with `NGage-rbf-debugger-`. Its `build-info.txt` shows `DDR debugger: on`.
Check timing for that fit. The debugger adds fanout, uses block RAM and
shares DDR bandwidth with flash and saves.

* Turn on **Debug overlay** in the OSD and decode a screenshot with
  [mister_dbg.py](../tools/mister_dbg.py). Hiding the overlay leaves
  the recorders running.
* Use [mister_trace.py](../tools/mister_trace.py) for exception-triggered
  CPU, data and bus histories. Its `fetch-sti OUT.txt` command extracts
  readable text from the same ring used by the live reader below.
  Use `fetch-sti OUT.txt --legacy` only with earlier raw-ring builds.
* The text ring retains 1,024 STI writes of one to four bytes each.
  For longer logs, start the live reader before reproducing the issue.

With a debugger build running, replace `MISTER` with the host name.
The reader needs Python 3 on MiSTer and maps only the diagnostic area
of `/dev/mem`, read-only. Stop with Ctrl-C.

```sh
ssh root@MISTER 'python3 - --follow' < tools/ngage_runtime_diag.py > runtime.jsonl
```

Check for advancing `snapshot` sequences. DDR can retain an earlier
session after a core change. A static header alone cannot identify the
running build. A stalled DDR path can also prevent publication.

* `text` carries a firmware STI write, its cycle and warm reset generation.
  Concatenate `raw_hex` for the exact bytes. One write can span multiple
  byte lanes. A 256-entry FIFO absorbs bursts. `producer_drops` counts
  lost writes and `reader_gap` counts records overwritten before polling.
* At 104 MHz the recorder requests four snapshots per second. They include
  CPU and bus progress, waits, IRQ masks, keys, save activity, the first
  exception and writes to the kernel fault record at `0x0c0047f0..f8`.
  Exception bits 0, 1 and 2 mean data abort, prefetch abort and undefined
  instruction. The bus address sampled alongside an exception may belong
  to a different transfer. `recent_pc` and `recent_bus` each hold up to
  16 entries, oldest first. Writeback PC is the stage value (instruction
  address plus 8 in ARM or 4 in Thumb). History insertion pauses during
  a snapshot copy. The counters and STI capture continue. The 32-bit cycle
  counter wraps about every 41 seconds.

The NGT3 format uses 64 KiB at `0x331f0000`, after the exception dumps
and before PMM at `0x33200000`. The earlier core's diagnostic address
falls inside CS0 here. At startup the recorder reads the retained session
number once and increments it. A CPU reset preserves the session.
The header publishes the last committed text sequence and drop count.
There are 1,024 32-byte records at offset `0x100` and alternating snapshot
slots at `0xf000` and `0xf400`. Each begins with sequence and session
and ends with sequence and its complement. The writer clears that seal
before reuse. The reader checks it before and after the copy.

Run `make -C sim runtime top-debugger` to test the recorder and reader
under stalls, overflow, wrap and reset, then boot the whole-core test
programs with the debugger. The normal `top` bench also checks the
overlay. For offline decoding use
`python3 tools/ngage_runtime_diag.py --file sim/build/docker/runtime/sample.bin`.

## Tests

Install Docker for RTL lint and simulation. The Make targets build and
run the models with the official `verilator/verilator:v5.054` image,
pinned in [sim/verilator.image](../sim/verilator.image). Docker fetches
it on first use. Check the version with
`sim/verilator.sh verilator --version`.

The [runner](../sim/verilator.sh) mounts the checkout at its original
path and runs as your user. Keep bench inputs and outputs in the checkout.
Board tests run sequentially and write to `sim/build/docker/`.
Use `make help` to list the benches. Python, the ARM tools, QEMU and
Yosys run on the host.

| Command | Checks |
| --- | --- |
| `make lint` | Top level, peripherals and CPU SystemVerilog |
| `make test` | Board devices, memory system and MiSTer integration |
| `make -C sim bt bt-serial bt-setup` | Offline QD controller, setup screen and [Bluetooth bridge](BLUETOOTH.md) UART at the CBUS registers |
| `python3 test_bt_bridge.py` [on MiSTer](BLUETOOTH.md#verification) | Native bridge, setup, discovery, connection, data and disconnect |
| `make -C sim save pmm-save pmm-date` | Flash writeback and date records on both phones |
| `make -C sim flash-slots` | Clock enables and register holds for the three-cycle NOR paths in [NGage.sdc](../NGage.sdc). Requires sv2v and Yosys. |
| `make -C sim flashcopy hps-read-test` | CPU flash copy and HPS disk reads. Requires ARM bare-metal binutils. |
| `make scramble-check` | Python and C flash descramblers. The `ddrflash` bench checks the RTL. |
| `make pmm-check` | Check both release ZIPs against the command-line tools and test overwrite protection. Requires Python 3. |

### CPU changes

Quartus Prime Lite 17.0.2 and Verilator read the SystemVerilog under
[rtl/cpu](../rtl/cpu/) directly. Add new compilation units to
[arm925t.qip](../rtl/cpu/arm925t.qip) and [lint/rtl.f](../lint/rtl.f). The local
CPU suite needs Python 3 and `arm-none-eabi` binutils.

```sh
make lint
make -C sim/cpu bins run
```

See [CPU verification](CPU.md#verification) for targeted checks, QEMU
comparisons and the tests that require older Git history. Use
[hardware measurements](PROGRESS-LOG.md) for performance comparisons.

## Boot the firmware

With your QD 4.10 MCU file and language pack, create the two raw flash
images and start the whole-core Verilator bench.

```sh
python3 -I tools/mkimage.py phoenix RH2941.0C1 RH2941.021 -o build/coreboot
make -C sim coreboot
```

The bench reads `build/coreboot/cs0.bin` and `cs1.bin`. Its default limit
is one billion clocks. A full boot can take hours. Set `CORE_ARGS` to
change the limit or enable tracing, for example
`CORE_ARGS='--devlog --cycles 400000000'`.

For MiSTer, copy the two images as `boot0.rom` and `boot1.rom` respectively.
Keep the scrambled CS0 bytes intact. The `--plain` option produces a
decoded image for disassembly. The [firmware guide](FIRMWARE-PROFILES.md)
covers language packs, image sizes and launchers.

### Startup files

```sh
python3 -I tools/mkphone.py --qd build/new-phone
python3 -I tools/mkpmm.py --list build/new-phone/boot1.vhd
```

The first command creates the [QD drives](../releases/blank-drives.zip?raw=true)
with FixQD on C:. Omit `--qd` for the original N-Gage's blank drive and
settings. The command refuses to overwrite either file. Use `--original`
with `mkpmm.py --list` to read the original N-Gage's 16 KiB sectors.

### QEMU reference model

[model/build.sh](../model/build.sh) builds QEMU with the `ngage-qd`
machine. It needs zsh, QEMU build dependencies and the ARM cross toolchain.
To run the same images as the Verilator bench for 60 seconds, use

```sh
model/build.sh
NGAGE_FLASH0=build/coreboot/cs0.bin NGAGE_FLASH1=build/coreboot/cs1.bin \
  model/run.sh -t 60
```

The model creates `c.vhd` and `pmm.vhd` in `model/.out/` and reuses them
on subsequent runs. [model/run.sh](../model/run.sh) lists options for
input scripts, screenshots, logs and alternate drives.

## Game cards

```sh
python3 -I tools/mkcard.py game.aaruf build/game
python3 -I tools/mkcard.py --folder other-game.zip build/other-game
```

Folder builds require mtools. Extracting a game archive also requires
`unar`. Copy the `.mmc` file to MiSTer. For QEMU, set `NGAGE_MMC` to the
`.img` file and keep its `.cid` and `.csd` files beside it.
[mkcard.py](../tools/mkcard.py) documents the 512-byte `NGAGEMMC` trailer
that carries those registers in a MiSTer image.

## Browser tools

The site build requires Python 3 and Node.js. Firmware and games stay
in the browser.

```sh
npm ci --prefix web
npm test --prefix web
npm run build --prefix web
python3 -m http.server --bind 127.0.0.1 --directory web/public
```

Open [localhost:8000](http://localhost:8000/). To test with your own files,
run `node web/test.mjs PACKAGE.exe` or `node web/test-cards.mjs GAME.zip`.
