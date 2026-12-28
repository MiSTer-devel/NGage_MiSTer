# ARM925T

The core implements the ARMv4T instruction set used by the TI ARM925T
in Nokia's UPP_WD2. It runs ARM and Thumb code at 104 MHz. The
eight-stage pipeline was written for this project. The caches, MMU,
CP15, register file, writeback stage and bus merger derive from
Revanth Kamaraj's ZAP processor. [NOTICE](../rtl/cpu/NOTICE) lists the
files and their provenance.

## In the core

[NGage.sv](../NGage.sv) connects [arm925t](../rtl/cpu/arm925t.sv) to
the UPP interrupt controller and the memory bus. The CPU shares the
bus with DMA. Synchronous reset holds the CPU until both flash images
are valid and the loader finishes restoring the mounted drives and
updating the date. Execution starts at address zero in CS0.

| Signal | Contract |
| --- | --- |
| `clk`, `reset` | One clock and a synchronous, active-high reset |
| `irq`, `fiq` | Active-high levels through two-stage synchronizers |
| `bus_req`, `bus_we` | Hold the request and payload stable until `bus_ack` or `bus_err`. The next transfer can start on the following cycle. |
| `bus_addr`, `bus_be` | Word-aligned byte address. Enable bit 0 selects bits 7:0. |
| `bus_wdata`, `bus_rdata` | 32-bit words. Read data is valid on completion. |
| `bus_burst`, `bus_bte` | A high burst flag promises another beat. `00` is linear, `01` wraps within four words. |

Cache fills can start at the requested word and wrap. Writebacks start
at word zero. Uncached accesses and table walks use single beats.
[The bus merger](../rtl/cpu/arm925t_wb_merger.sv) arbitrates instruction
and data requests.

## Pipeline

[arm925t_core.sv](../rtl/cpu/arm925t_core.sv) issues one instruction
at a time and retires in order.

| Stage | Work |
| --- | --- |
| F1 | Read the branch predictor, instruction cache and I-TLB using the PC. |
| F2 | Check tags and permissions. Queue the instruction, PC, execution state and prediction. |
| D1 | Expand Thumb instructions, sequence block transfers and start register reads. |
| D2 | Select operands, check pending writes and resolve unconditional direct branches. |
| S | Forward and shift operands and start multiplies. |
| A | Evaluate conditions, update flags, finish arithmetic, calculate addresses and redirect fetch. |
| M | Check the D-TLB and data cache. Merge forwarded store bytes. |
| W | Handle the cache response, register writes, faults and retirement. |

### Prediction

The [predictor](../rtl/cpu/arm925t_predict.sv) has 4,096 entries and
an eight-entry return stack. A partial tag match can start a RAM read.
The full PC tag, ARM or Thumb state and generation must match before the
prediction can reach the bus, fetch queue or return stack. On generation
wrap, predictions miss until the table clears.

The ARM sequence `MOV LR, PC` followed by `LDR PC, [...]` calls through
a table. The predictor pushes the address after the load so a nested
return preserves the outer caller's link. The loaded PC determines
the actual target. [arm9_indirect.S](../sim/cpu/tests/arm9_indirect.S)
exercises this case.

### Load dependencies

A tag match can arrive before the cache acknowledges the load. A reader
must keep the operand pending until the correct response arrives, even
if a later instruction writes the same register. A miss locks the
destination until the critical word returns. The cache retains the
original access size, rotation and sign extension for that word.

An access also retains its original privilege across retries. For
example, the flash driver's FIQ handler can return to user mode while
a privileged store is still pending. `LDRT` and `STRT` select user
permissions for the data access only.

## Memory system

Both caches are fixed at **32 KiB** in builds and tests. Each has
1,024 sets, two ways, 16-byte lines and a per-set LRU bit. Tags and
indices use virtual addresses. The firmware handles aliases and DMA
coherency.

- The D-cache uses VA[13:4] and stores the physical address for writeback.
  The I-cache XORs VA[17:14] into the low four index bits to spread out
  code spaced 16 KiB apart. The I-cache only issues reads. CP15 can
  invalidate it, and only the D-cache needs dirty lines and writeback.
- CP15 reports the phone's 16 KiB instruction and 8 KiB data caches.
  One firmware index selects all four D-cache sets sharing VA[11:4].
  TI configuration bit C selects whether bit 31 names one way or the
  operation covers both. Virtual-address operations use the full index.
- With the MMU off, the bootstrap can still cache instructions.
  Data accesses bypass the cache.
- The [store queue](../rtl/cpu/arm925t_store_queue.sv) holds 16 words.
  With the MMU and write buffer enabled, a write-back store miss
  normally posts a physical write without allocating a line. Write-through
  hits also update the cached copy. The queue drains in order before
  fills, walks and maintenance writes. An uncached `SWP` is synchronous.

### Instruction translation

Instruction and data translations have separate buffers. Each side
holds 64 sections, 32 large pages, 64 tiny pages and 256 sets of two
small pages. Only the small-page buffer has two ways. This keeps pages
at the same offset in two 1 MiB Symbian chunks from evicting each other
on every access.

**Keep the I-TLB walk guard.** Symbian EKA1 remaps process data and can
invalidate only the D-TLB. A predicted branch into another process's
heap could otherwise cache that process's mapping in the I-TLB.
SPMark04 FillRate executes code from its heap and exposed this fault
as `KERN-EXEC 3`.

Fetch waits to start a walk until the instruction is next to execute.
A redirect cancels a waiting miss. After changing fetch or translation,
run [arm9_itlb_spec_rtl](../sim/cpu/tests/arm9_itlb_spec_rtl.S).

## CP15 and exceptions

CP15 operations wait for older instructions to retire, then restart
fetch with the new state. See [arm925t_cp15.sv](../rtl/cpu/arm925t_cp15.sv)
for the register decode.

| Register | Behavior |
| --- | --- |
| c0 | Main ID `0x54029252` and cache type `0x05109149`. TI bit O selects part `0x915`. |
| c1 | Reset `0x70`. Writable M, A, C, W, S, R, I and V. V selects high vectors at `0xFFFF0000`. |
| c2, c3 | Translation table base and domain access control |
| c5, c6 | Fault status and address. Data aborts update both. Prefetch aborts leave them unchanged. |
| c7 | Cache clean and invalidate, D-cache line operations by address or index, write-buffer drain and wait for interrupt |
| c8 | Invalidate I, D or both TLBs. Single-entry operations flush the selected TLB. |
| c10 | TLB lockdown value reads back but has no effect |
| c13 | FCSE process ID in bits 31:25 |
| c15 | TI configuration, I_max, I_min, thread ID and wait for interrupt |

With alignment checking enabled, misaligned word and halfword accesses
abort before memory transfer or base writeback. With it disabled,
unaligned word loads rotate the data. `BX` switches ARM and Thumb state.
The two halves of Thumb `BL` can be interrupted independently.

## Differences from the phone

The pipeline predicts branches and uses fixed multiply latency. Memory
timing depends on MiSTer's SDRAM, which also holds the flash images. The phone has smaller caches
and two 64-entry TLBs. Cycle counts can differ substantially by workload.
Use [hardware benchmarks](PROGRESS-LOG.md) to measure the difference.

- Disabling a cache discards its contents. Clean dirty D-cache lines first.
- Cache and TLB lockdown, big-endian operation and CP14 debug are unsupported.
- A bus error on a posted write or cacheable D-cache fill does not raise a
  data abort. Uncached accesses and translation walks can report faults.
- `STR` and `STM` store the instruction address plus 8 for the PC.
  Other implementation-defined cases are listed under [GBA tests](#gba-tests).

## Verification

Use [the local CPU build](BUILDING.md#cpu-changes) for the full suite.
For a focused check, set `T` to one or more test names without `.S`.

```sh
make -C sim/cpu bins run T=arm9_itlb_spec_rtl
```

The bench runs the same SystemVerilog as Quartus. Extra bus latency varies over `0:0`,
`0:3` and `2:9` (minimum:maximum clocks). Include those waits when
reporting simulated results. The first setting produces signatures and
traces in `sim/cpu/build/rtl/`. A full run can write several GiB.
Use `T` for focused runs and remove the traces after comparison.
The Verilator model runs in [Docker](BUILDING.md#tests). Use
`make -C sim/cpu all` for the full local run with QEMU comparison.
To run the RTL over SSH, add `REMOTE=myserver`. The server needs Docker
and Make. The ARM tools and QEMU stay local. Use a dedicated directory
for the remote copy (`RDIR`, default `~/.cache/NGage_MiSTer/cpu`).

The standalone scripts in [sim/cpu/quartus](../sim/cpu/quartus) take
`BUILD_HOST` for the SSH host and an optional `BUILD_DIR` relative to
its home directory.

| Change | Relevant [tests](../sim/cpu/tests/) |
| --- | --- |
| Fetch and translation | `arm9_itlb_spec_rtl`, `arm9_tlb_assoc_rtl`, `arm9_tlb_stale_rtl`, `mmu_page` |
| Load forwarding and write order | `arm9_late_hit`, `arm9_waw_order_rtl`, `arm9_dep_waw_rtl` |
| Cache maintenance and stores | `dcsize_rtl`, `walloc_posted_rtl`, `buffer_modes` |
| Exceptions and mode changes | `tbl_irq`, `fiq_perm`, `fiq_movs`, `mmu_sect` |
| Pipeline cycles | `arm9_cycles`, `arm9_predict`, `arm9_indirect` and [expected counts](../sim/cpu/units/) |

After a full RTL run, `make -C sim/cpu qemu diff` compares signatures
and instruction traces with QEMU's `ti925t`. Install `qemu-system-arm`
and `arm-none-eabi-gdb`. Tests tagged `@@ qemu: no` need RTL-specific
behavior. Random ARM and Thumb tests use seeds 1–8 with and without caches.

Run component tests with `make -C sim/cpu units-frontend units-decode units-execute`.
The aggregate `units` target also runs `units-proofs`, which reads
`9037af9`, `631b6a0` and `dcf5c74` from Git. Those revisions are absent
from this repository. The SAT proofs use Yosys with the slang plugin
(`read_slang`). Set `YOSYS_SLANG` to the plugin path if it is outside
Yosys's plugin directory.

Quartus 17.0.2 can silently turn reads of packed fields named `first` or
`last` inside functions into zero. Keep the descriptive names `first_reg`,
`first_uop` and `last_uop`. When changing the pipeline, check the synthesis
report as well as the simulations. CI rejects warnings 10030 and 10241
for the CPU and checks that `newer.sp`, `older.sp`,
`w.sp` and `w_cls.serial` survive synthesis.

### GBA tests

The bench translates [jsmolka's ARM and Thumb tests](../sim/cpu/ext/gba-tests/NOTICE)
to GNU assembler syntax. The [Makefile](../sim/cpu/Makefile) skips cases
that depend on GBA memory or ARM7TDMI behavior.

| Case | ARM | Thumb |
| --- | --- | --- |
| PC in a register-specified shift | 224, 225 | |
| CMP with Rd = 15 | 234, 235 | |
| Stored PC value | 356, 510 | |
| GBA memory at `0x80000000` | 362 | |
| Misaligned halfwords | 408, 409 | 211, 212, 219 |
| Empty register lists | 513–515, 530–532 | 227–229 |
| STM writeback with the base later in the list | 522–529 | 230, 231 |

The QEMU variants also skip unaligned word accesses that QEMU aborts
on (ARM 354, 355, 407, 452, 508 and Thumb 204, 216, 221, 225, 233).
