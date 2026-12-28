# CPU payload tests

The bench runs 14 ARM and Thumb routines on the native ARM925T RTL and checks
their output against the guest's expected results and a Unicorn run.
Use [QDBench](../../../docs/PROGRESS-LOG.md#mister-and-n-gage-qd) on
hardware to compare all 15 routines, including `transpose4`.

## Inputs

Install Python 3 with Unicorn and Pillow 12.1 or later, GNU Arm
bare-metal tools (`arm-none-eabi-gcc`, `ld`, `objcopy` and `nm`) and Docker.
The runner uses `verilator/verilator:v5.054` and checks the hashes of
the input files from your own dumps.

- `--rom` accepts the [reference N-Gage QD 4.10](../../../docs/FIRMWARE-PROFILES.md#n-gage-qd)
  `boot0.rom` directly, or the decoded original N-Gage (NEM-4) factory `core.bin`.
- `--spmark-dir` contains `3DTEST.DLL`, `libGLES_CM.dll` and `TEST.JPG`.
- `--fixtures` points to the parent of these three game directories.

```text
super_monkey_ball/local/SuperMonkeyBall.app
sega_rally/local/6R12.app
asphalt_urban_gt/local/6R67.app
```

The runner and QDBench builder identify the image by SHA-256. They look
up the three Symbian DLLs in its ROM directory and check the imported
functions against their expected offsets. All three DLLs fit in the QD's
first flash chip. The simulation runs individual routines with a test
driver, so it needs neither `boot1.rom` nor a phone save.

## Run

Run from the repository root with a new `--name` for each run. The runner
snapshots the [CPU sources](../../../docs/BUILDING.md#cpu-changes) and
headers before building the model.

```sh
python3 sim/cpu/payload-bench/run.py --list
python3 sim/cpu/payload-bench/run.py --name check \
  --rom /path/to/boot0.rom --spmark-dir /path/to/SPMark --fixtures /path/to/games
```

Repeat `--case` and `--profile` to select workloads and memory waits.
The defaults are all 14 workloads at `0:0` and `2:9` extra instruction
and data waits. Each test must repeat exactly and reject a deliberately
wrong result.

## Cache effects

`build/cpu-payload/NAME/result.json` contains the firmware model, hashes, checks and
seven counter windows per workload and wait profile. Skip the first two
warmups and inspect `rows[].windows[].lines` for line fills. Report
the wait profile with cycle counts. Changing the profile leaves both
32 KiB caches intact.

A warm loop can miss the cost of fetching code and data. In one
`2:9` run, `matrix4` took 18,212 clocks without a single measured fill.

The simulator omits `transpose4` because the caller and function collide
in one section TLB slot. Repeated walks exaggerated the cost of the
[I-TLB guard](../../../docs/CPU.md#instruction-translation). On MiSTer,
32 transposes took 963 clocks both before and after that change.
