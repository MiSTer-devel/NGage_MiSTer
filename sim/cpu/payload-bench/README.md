# Original payload CPU correctness checks

Use [QDBench](../../../tools/phonebench/build.sh) on MiSTer to measure the
15 kernels under Symbian. Run the same app on the QD for a direct phone
comparison. Use the simulator for correctness and pipeline diagnostics.
It checks 14 kernels against guest results and an independent Unicorn run.

| Group | Workloads |
| --- | --- |
| SPMark04 | 16 Matrix4 products |
| GLES | 16 triangle edge setups, 176×208 16-bit fill, 1,023-pixel 16-bit tail, 2,051-byte 8-bit tail |
| Super Monkey Ball | Forward and reverse texture loops |
| Sega Rally | Span, fill, and full 176×208 scan with the original FbsCli helpers |
| Asphalt Urban GT | Table, double lookup, and single lookup loops |
| JPEG | Original Thumb 8×8 error diffusion block |

## Cache effects

Only QDBench runs `transpose4`. In the simulator the caller and the
function map to the same section TLB slot. Every call and return can
cause another page-table walk. This made a [correctness fix](../../../docs/PROGRESS-LOG.md#2026-12-08-the-payload-bench-run-here-what-its-transpose-case-measures-its-kernels-as-a-program-for-the-phone)
look like a large slowdown. On MiSTer the same 32 transposes took 963
clocks before and after the fix. Keep the speculative instruction walk
guard and the `arm9_itlb_spec_rtl` regression.

The bench runs the core's cache RTL and checks that the MMU and both
caches are enabled. It uses synthetic memory waits. Both the board and
the bench have 32 KiB each for instructions and data. CP15 reports the
phone's 16 KiB and 8 KiB. Changing `--profile` only changes waits.

In the [historical December 12 baseline](../../../docs/PROGRESS-LOG.md#application-code-in-simulation),
13 of 15 workloads had zero line fills in all five measured windows at
both wait settings. Check `rows[].windows[].lines` after the two warmups.
At `2:9`, `matrix4` took 18,212 clocks with zero fills. This says little
about speed in a game. Use board runs for performance comparisons.

## Run

Use Python 3 with Unicorn and Pillow 12.1 or later, the GNU ARM cross toolchain
(`arm-none-eabi-gcc`, `ld`, `objcopy`, and `nm`), and Docker. The runner
uses the Verilator project's image (`verilator/verilator:v5.054`, published
for x86 and ARM hosts) and fetches it on first use. The container runs offline
with the selected RTL and testbench copied to the run directory. Proprietary
inputs are supplied from local dumps and stay out of Git.

Point `--rom` at the decoded NEM-4 factory `core.bin`. The SPMark directory
contains `3DTEST.DLL`, `libGLES_CM.dll`, and `TEST.JPG`. The game fixtures
root uses the layout below, which also matches the original project's
`tests/cpu` directory. The runner checks each file it uses against the
previously qualified content hash.

```text
super_monkey_ball/local/SuperMonkeyBall.app
sega_rally/local/6R12.app
asphalt_urban_gt/local/6R67.app
```

From the repository root:

```sh
python3 sim/cpu/payload-bench/run.py --list
python3 sim/cpu/payload-bench/run.py --name check \
  --rom /path/to/core.bin --spmark-dir /path/to/SPMark --fixtures /path/to/games
```

The default is all 14 workloads at `0:0` and `2:9` code:data extra waits.
Repeat `--case` and `--profile` to select a subset. For example, use
`--case fill16_tail --profile 0:0` with the ROM and SPMark directory.

Before testing an SV change, update the generated CPU with
`make cpu-gen`. The runner checks the generated source selected by the
FPGA project. Each run builds the model once and reuses it across cases.

## Results

Use a new name for each run. `build/cpu-payload/NAME/result.json` records
input and harness hashes, guest checks and seven windows of raw diagnostic
counters for each workload and wait profile. The first two windows warm
the caches. Each run must repeat exactly, and a deliberately wrong output
must fail at the guest result mailbox. The JPEG check also matches the
original instruction histogram with explicit Thumb BL suffix accounting.

Scalar beats have independent synthetic waits. A read burst transfers two
halfwords per word. These counters help diagnose the pipeline. For a
speed comparison, use the same QDBench app and settings on both systems
and run [report.py](../../../tools/phonebench/report.py) on their result files.
