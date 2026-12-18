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

The [December 16 release](../releases/NGage_20261216.rbf?raw=true) met
104 MHz with fitter seed 25. [NGage.qsf](../NGage.qsf) sets the default
seed for the current sources.
To reproduce a fit, keep the Quartus version, sources, seed and
[menu version](../rtl/version.vh) fixed. Even a different date in the
menu can change placement.

### Other ways to build

- Pull requests that change build inputs use seeds 1–20. For branches in
  this repository, add `<!-- quartus-seeds=20x4 -->` to the PR description
  for automatic retries. If no build meets timing, CI tries seeds 21–40,
  then 41–60, then 61–80. It stops after the first batch with a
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
- For hardware debugging, enable `NGAGE_DEBUG=1` in `NGage.qsf` before
  compiling. Turn on **Debug overlay** in the OSD and decode a capture
  with [mister_dbg.py](../tools/mister_dbg.py). The same flag enables
  CPU and bus traces and the firmware STI log in DDR3. Read them with
  [mister_trace.py](../tools/mister_trace.py). The board benches also
  set this flag to expose the signals they check.

## Tests

RTL simulation uses Verilator 5 and a C++17 compiler. `make help` lists
the individual benches. The board tests run sequentially and write to
`sim/build/`.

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

Edit the SystemVerilog under [rtl/cpu](../rtl/cpu/). Quartus uses
`arm925t_gen.v`, which [gen_cpu.sh](../tools/gen_cpu.sh) generates with
sv2v. Regenerate it after edits. The local CPU suite needs Python 3
and `arm-none-eabi` binutils.

```sh
LC_ALL=en_US.UTF-8 make cpu-gen
LC_ALL=en_US.UTF-8 make cpu-gen-check
make -C sim/cpu bins run
```

The locale controls the order in which Bash passes source files to
sv2v. On macOS, `en_US.UTF-8` and sv2v 0.0.13 reproduce the checked-in file.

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
