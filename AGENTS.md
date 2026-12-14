# CPU performance comparisons

Measure the ported kernels with [QDBench](tools/phonebench/build.sh)
on MiSTer. Use the same app on the phone when comparing with the QD.
Check gameplay separately with the same scenes and inputs.

Use `sim/cpu` for correctness and pipeline diagnostics. Keep both
caches fixed at 32 KiB in every build and test. CP15 reports the N-Gage
QD's 16 KiB instruction and 8 KiB data caches for firmware compatibility.
Report memory waits with simulated results. [Warmed loops can hide
cache misses](sim/cpu/payload-bench/README.md#cache-effects).

Keep the I-TLB walk guard and run `arm9_itlb_spec_rtl` when changing
fetch or translation. Symbian can remap data and invalidate only the
D-TLB. A speculative instruction walk could cache the wrong process’s
mapping. The old simulated transpose test exaggerated the cost of this
fix by forcing repeated walks.

Before claiming a change keeps up with the phone, compare the candidate
RBF on MiSTer with the same workloads on the QD. Use
[SPMark04](docs/PROGRESS-LOG.md#2026-12-08-the-branchs-speed-beside-masters-on-the-board-and-in-simulation)
for application throughput and
[QDProbe](docs/PROGRESS-LOG.md#mister-and-n-gage-qd) for individual loops.
