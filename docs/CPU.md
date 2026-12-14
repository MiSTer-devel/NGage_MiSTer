# CPU: the ARM925T

The N-Gage QD's processor is the TI ARM925T inside Nokia's UPP_WD2 ASIC: an
ARM9TDMI integer core (ARMv4T: ARM and Thumb), TI's CP15 with an MMU, a
16 KB instruction cache and an 8 KB data cache (2-way, 16-byte lines).

The core's CPU is this project's own implementation of it, `arm925t`:

- an eight-stage integer pipeline written for this project
  (`arm925t_core` and its stage files);
- caches, an MMU, CP15, a register file, a writeback stage and a bus
  merger derived from the ZAP processor (Revanth Kamaraj,
  GPL-3.0-or-later) and changed to behave as the ARM925T's. ZAP's own
  pipeline is not part of it.

Every module and file is named `arm925t_*`. `rtl/cpu/NOTICE` lists which
files come from ZAP and what was changed in them.

Earlier names, for reading docs/PROGRESS-LOG.md and the reports in
docs/consults: until 2026-11-18 the pipeline was called "V2" or "ARM9V2"
(`arm9v2_*` in `rtl/cpu/arm9v2/`), the ZAP-derived files were `zap_*` in
`rtl/cpu/zap/`, and the module below the top was `zap_top`. Two other
pipelines existed in October 2026 and are gone: ZAP's own 17 stages, and a
first replacement called "ARM9" (`rtl/cpu/arm9/`, of which only the ALU
remains, as `arm925t_alu`). "ARM9" in a test's name means the architecture.

This document covers the design, every known difference from a real
ARM925T, how it is tested, and the FPGA numbers.

## Files

- `rtl/cpu/arm925t.sv`: the top, which the rest of the core instantiates.
  Its configuration is fixed.
- `rtl/cpu/arm925t_top.sv`: the pipeline, the two caches with their MMUs,
  the interrupt synchroniser and the bus merger.
- `arm925t_core.sv` with `arm925t_fetch`, `arm925t_front_decode`,
  `arm925t_decode`, `arm925t_execute`, `arm925t_forward`, `arm925t_rotate`,
  `arm925t_alu` and `arm925t_predict`: the pipeline. `arm925t_writeback`
  and `arm925t_register_file`: retirement and the banked registers.
  `arm925t_cp15`: the coprocessor.
- `arm925t_icache` and `arm925t_dcache` (each with its `_fsm`),
  `arm925t_cache_tag_ram`, `arm925t_store_queue`: the caches.
  `arm925t_tlb`, `arm925t_tlb_check`, `arm925t_tlb_fsm`,
  `arm925t_tlb_buffer`: the MMU.
- `rtl/cpu/NOTICE` and `rtl/cpu/LICENSE`: provenance and licence. Changes
  to the ZAP-derived files are tagged `ARM925T:` in the source.
- Every parameter's default in these files is the value the core is built
  with.
- The sources are the one design the core is built from. They have no
  feature switches: the timing work's one-bit parameters were folded in on
  2026-11-18, each at the value the core was built with, and the forms
  they chose between are gone (git history has them). Seven one-bit
  parameters remain, each because two instances of a module differ in it
  (the instruction side and the data side, or two RAMs). The cache
  unit's sizes are parameters as before (the line, the ways, the two
  sizes), and since 2026-12-02 VALID_GROUP, the sets a valid flag stands
  for, is one of them: both caches set it to sixteen. Names such as
  `FREE_SELECT` or `REG_DONE` in comments and in docs/PROGRESS-LOG.md
  label parts of the design; the head of the file that holds a part says
  what it is.
- The RAMs are Altera megafunctions. The benches model them in
  `sim/stubs`. Assertions check cache geometry and bus ownership.
- `rtl/cpu/arm925t_gen.v`: the Verilog-2005 netlist Quartus compiles,
  made by `tools/gen_cpu.sh` (sv2v, plus the Quartus fix described in
  the script). `make cpu-gen` regenerates it and
  `make cpu-gen-check` fails when it is out of date, so regenerate after
  any change under `rtl/cpu/`.
- `sim/cpu/`: the Verilator bench, the tests, the unit benches of the
  pipeline's parts (`sim/cpu/units`), the QEMU comparison, the boot bench
  (see Verification), and standalone Quartus trials of the CPU and its
  parts (`sim/cpu/quartus`).

## Interface

`arm925t` has one clock, a synchronous active-high reset, two interrupt
inputs and one memory bus master.

The CPU has one configuration for all builds and tests.

- The reset value of control bit V, the ARM925T's HIVECS pin, is 0
  (vectors and reset address at 0; the N-Gage boots from CS0 at 0).
- Both caches hold 32 KiB with 1024 sets, two ways and 16-byte lines.
  The RTL and benches use the same capacity in `arm925t_defines.svh`.
- CP15 reports the phone's 16 KiB I-cache and 8 KiB D-cache so that
  firmware uses its usual maintenance loops. An indexed operation visits
  all four D-cache sets that share bits [11:4]. An operation by virtual
  address uses the full set index [13:4]. Both caches are VIVT and rely
  on the firmware's alias and DMA maintenance.
- The small-page TLBs have two ways of 256 entries; the section, large-page
  and tiny-page buffers are 64, 32 and 64 entries, one way.

Ports:

- `clk`, `reset`: reset is synchronous; drive it from a flip-flop.
- `irq`, `fiq`: level-sensitive, active high (the inverse of nIRQ/nFIQ).
  They pass a two-flop synchroniser (`arm925t_sync2`).
- `bus_req`, `bus_we`, `bus_addr[31:0]`, `bus_be[3:0]`, `bus_wdata[31:0]`,
  `bus_burst`, `bus_bte[1:0]`. The arbiter registers the address and control
  and selects registered write data. It takes a clock to launch a new
  cache request. The arbiter advances a burst locally on each response.
- `bus_rdata[31:0]`, `bus_ack`, `bus_err`: the response.

Bus protocol:

- A request is held, unchanged, until the cycle in which `bus_ack` or
  `bus_err` is high. That cycle completes it and carries the read data. The
  next request can start in the following cycle, so a responder must not
  take `bus_req` in its ack cycle as a new request.
- `bus_addr` is a byte address with bits 1:0 zero. `bus_be` selects the
  bytes (`bus_be[0]` = bits 7:0) for writes and for uncached reads; reads
  return the whole word.
- `bus_burst = 1` promises another beat of the same cache line.
  A burst transfers `CACHE_LINE / 4` words. A 16-byte I-cache or D-cache
  fill can start with the requested word and wrap within the line
  (`bus_bte = 01`). Linear transfers (`bus_bte = 00`) include write-backs
  starting at word zero. Uncached accesses, table walks and fetches with
  the I-cache off use single beats.
- `bus_err` completes the beat. Uncached data accesses and table walks
  can raise a data abort and fetches can raise a prefetch abort. A
  cacheable D-cache fill takes the data without a data abort.
- On Wishbone, `wb_cyc = wb_stb = bus_req`,
  `wb_cti = bus_burst ? 3'b010 : 3'b111` and `wb_bte = bus_bte`.

## In the core

`NGage.sv` instantiates `arm925t` as the master of the memory system's
Wishbone port (`ngage_mem`, CPU side of its arbiter; the DMA controller is
the other master), with `irq`/`fiq` from the UPP interrupt controller
(`upp_periph`).

- Reset: a flip-flop holds the CPU in reset with the memory system and
  until both flash arrays are in DDR3 and any active C: restore has finished
  (`NGage.sv`). It then boots from CS0 at 0 and runs
  until the next core reset (OSD reset, the user button, new firmware).
- The picture is black until the firmware wakes the panel through the
  UPP's LCD interface. (A memory test and a test picture shared the bus and
  the panel until 2026-11-10.)

## Architecture

### The pipeline

Eight stages, single issue, in order (`arm925t_core.sv`):

| Stage | Work |
|---|---|
| F1 | The PC is a register; the predictor's, the I-cache's and the I-TLB's reads start from it. |
| F2 | Cache compare, way selection and permission; the raw instruction word goes into the fetch queue with its PC, state and prediction. |
| D1 | Expand Thumb, classify the instruction, sequence LDM/STM and launch the register bank reads. |
| D2 | Select the register values, check pending destinations and resolve unconditional direct branches. |
| S | Forward operands, rotate shifted inputs and start multiplication. |
| A | ALU, condition and flags, the effective address, the end of a multiply. Redirects are registered here. |
| M | The D-cache RAMs' read, launched by A; the D-TLB lookup and the cache compare from M's address register. |
| W | The cache's registered response, register writes, faults and retirement. |

S captures the base and offset for indexed transfers. The address
adder can start from these registers while the ALU resolves its
forwarding. A plain or post-indexed transfer can still take its
base in A. A post-indexed access sends the old base to the cache
while the ALU computes the new one. LDM and STM keep the first
base for the rest of the block.

The D-cache formats both ways and the preceding store during M.
Four byte enables select the forwarded store bytes. The cache registers
the merged word at M/W. A trusted hit can feed the ALU or a store
when the cache also acknowledges the load in W. If the tag matches
before that acknowledgment, a reader entering S can miss both the
bypass and the register write. It keeps the operand pending until its
own return arrives. [The late-hit test](../sim/cpu/tests/arm9_late_hit.S)
runs with the normal cache and forces replies through the registered
path in the CPU bench.

For an immediate shift of a primary ALU result, a second rotator in S
takes the M or W result directly. It selects the word and carry together.
A load feeding a shift or multiply waits in S for its operand register.
A shift by a register still takes a clock to read the amount.

An independent writer to the destination of an older scalar load can
enter A with a reservation. If the load is in W as the writer enters,
S checks for a trusted hit. If the load is still in M, A checks when
the load reaches W. A stopped pipeline keeps the reservation. The
short response from a departing victim cannot release it. On a miss
the D-cache locks the destination until the critical word returns.
Only one load can own the fill at a time. See `arm9_waw_order_rtl`
and `arm9_dep_waw_rtl` for replacement and read-modify-write cases.

A 4,096-entry branch predictor and an eight-entry return stack feed a
queue between F2 and D1. The index XORs PC[12:1] with a permutation
of PC[24:13]. Staggering pairs of 8 KiB regions keeps more branches
with regular spacing in different slots. The low four bits of the
tag and two bits of the generation can steer the next RAM reads.
A hit checks every remaining PC bit, the ARM or Thumb state and the
full eight-bit generation. If the quick check alone matches, F1 drops
the speculative read and repeats the sequential PC. That read cannot
reach the instruction bus, enter the queue or push the return stack.
Clearing the predictor advances the generation. When it
wraps, the predictor misses while it clears the table one entry per
clock. When training and lookup address the same entry, the read sees
the old entry. The next lookup sees the update. A correctly predicted
branch loses no fetch slot.

The ARM sequence `MOV LR, PC` followed by `LDR PC, [...]` calls through
a table. The predictor learns to push the address after the load,
which is the PC + 8 written by the MOV. A nested call can then return
without consuming the outer caller's link. The load result still decides
the actual target. Both hits and misses retire the registered target
from `LOAD_RETURN` once the destination is unlocked. A hit costs one
extra clock. If neither saved instruction needs
memory, the CPU can skip restarting the cache reads.
See `arm9_indirect.S` for a nested dispatch loop.

CP15 operations run in order while the pipeline waits.

A conditional LDM or STM still issues its first transfer for the normal
condition, fault and interrupt checks. Decode can stop walking the list
once it knows the condition fails. It waits until earlier instructions
can no longer change the flags. This shortcut excludes transfers involving
the PC or the S bit. See `conditional_block.S` for both outcomes of each
conditional predicate.

The cycle shapes are pinned by tests with exact counts (`arm9_cycles`,
`arm9_slots`, `arm9_branch_slots`, `arm9_predict`, `arm9_stream_timing`,
`arm9_tail`; the counts are the `*-cycles.txt` files in `sim/cpu/units`),
and the stages have unit benches there (`make -C sim/cpu units`).

**No walk for a fetch that is not executed** (WALK_GATE in
`arm925t_core`, since 2026-12-07 on master; it is not a matter of timing).
The fetch runs up to a dozen instructions ahead of execute and through
predicted branches and returns, and a prediction that is out of date
sends it to an address the program does not go to. The I-TLB's tables
used to be walked for such a fetch like for any other, and the entry
stayed, for whatever the address mapped to at that moment. An ARM9 cannot
make that entry: it fetches the two instructions behind the one it
executes and nothing else. EKA1 counts on it: it moves a process's data
chunks in and out of one range of addresses at every change of process
and invalidates the D-TLB alone. SPMark04's FillRate runs code it has
written into its heap; a predicted return into that code while another
process was in left an I-TLB entry for the other process's memory at the
heap's address, and the test was closed with KERN-EXEC 3 when it came
back (seen on the board on 2026-12-05 in a trial build whose TLBs held
64 entries a side; with these larger TLBs the page's own entry is nearly
always still there and no walk is made, but the fault is the same). The
I-TLB now walks only for a fetch that is the next instruction to execute:
the request itself, with nothing in the fetch queue, decode, A, M, the
skid record or W in the two clocks before and no fetch answered since
(the TLB takes this from registers of its own; taken straight from the
pipeline it cost the fits a quarter of a nanosecond). Until then the miss
waits as it does while a walk runs, and a redirect takes it away. With
it, an install makes the registered check stale on the instruction side
too, as on the data side: no second walk behind every install, which the
instruction side used to make for the next fetch address. Test
`arm9_itlb_spec_rtl`: a call taught to go to a page, the page given other
memory with the D-TLB alone invalidated, the call misled there and taken
back, the page given its memory again: the page's routine runs (the other
one's ran before).

Three sets of registers in the front of the pipeline used to load under a
decision that comes late in its clock; since 2026-12-02 they load without
it, and no clock of the CPU changed (Verification has the checks):

- The fetch queue (`arm925t_fetch`, QUEUE_STAGED). A push is decided by the
  cache's answer for the fetch in F2. The pushed packet is registered whole
  in every clock with a flag and its tail, and the entry takes it in the
  next clock. A push into an empty head selects the registered packet
  directly. A redirect selects slot zero. Otherwise the saved head
  supplies the packet, including any fill update.
- The predictor's return stack (`arm925t_predict`, STACK_STAGED). A write
  is decided by a repair's action or by the fetch accepted and predicted
  taken. Both possible writes are registered, the stack takes one in the
  next clock, and a repairing call supplies its link directly. Other
  repairs read the old top and the entry below it in parallel. A
  return with a nonempty stack takes the lower entry. A pending
  write to the selected slot supplies the new link on that edge.
- The predictor's training fields (`arm925t_execute`, BTB_FREE). They
  load on every clock with a record in A; only `o_btb_update` waits for
  A's finish, and the predictor reads the fields under it alone.

How the pipeline came to this shape, with the measurements behind each
boundary, is in docs/consults/2026-10-pipeline-design-record.md. That
record was written during the work under the name ARM9V2 and compares
against the ZAP pipeline it replaced; it is history, not a description
of the code.

### The memory system

Derived from ZAP's (rtl/cpu/NOTICE):

- Both 32 KiB caches are two-way, virtually indexed and tagged, with
  16-byte lines. Each way has 1,024 sets. The D-cache uses VA[13:4].
  The I-cache XORs VA[17:14] into the low four bits of that index to
  spread code spaced 16 KiB apart across sets. The full virtual tag
  remains in the RAM. The TLB and memory bus see the original address.
  Each cache compares the read and write sets on the edge that
  samples both addresses. A match selects the newly written bytes.
  A hit or fill updates one LRU bit per set. A fill takes an invalid
  way first and writes back a dirty victim before reusing its way.
  Only the D-cache can have a dirty victim. An instruction fill
  writes the saved way once the whole line is ready and fetch can
  accept it. A stall delays the write. A fill fault, clean or
  invalidate cancels it. The instruction RAMs use that write strobe
  directly, independently of the read enable.
  On a 16-byte instruction fill with a first-beat guarantee against
  late errors, F2 can be waiting on another miss. If its virtual tag
  matches and the set differs, installing the old line cannot change
  the new lookup. A held, translated and permitted miss can therefore
  start a fresh burst at installation while fetch retries the PC. Each
  burst gets its own valid bits and error checks.
  The D-cache keeps each line's physical address, so cleaning needs no
  table walk. The bus address and data are ready alongside the
  strobe. During write-back only the word index changes on an
  acknowledgement. The strobe determines which beats are valid.
  A way's valid bits are a live
  flag for every sixteen sets (flip-flops, cleared in one clock by an
  invalidate) and a block RAM with a lane a set, which the first install
  into a dead group rewrites whole; its dirty bits are the same by
  sixteen (`arm925t_cache_tag_ram`, VALID_GROUP; four sets a flag until
  2026-12-02).
- MMU: ARMv4 sections, coarse and fine tables with large, small and tiny
  pages, domains, access permissions with S and R, FCSE PID. Separate I and
  D TLBs, each four buffers, one per page size: 64 sections, 32 large and
  64 tiny pages, direct-mapped, and the small pages in two ways of 256
  entries (a set's ways are replaced in turn). A hardware table walker on the bus.
- CP15 (`arm925t_cp15.sv`): carries out MCR/MRC while the pipeline waits.

### ARM925T behaviour

Identity and CP15:

- c0 reads the main ID 0x54029252 and cache type 0x05109149 (2-way,
  16-byte lines, 16 KB I, 8 KB D). With TI configuration bit O set the ID
  reads part 0x915, as on QEMU's ti925t. Writes to c0 are ignored.
- c1 control: M, A, C, W, S, R, I and V are writable; bits 6:4 read 1, B
  (bit 7) and the rest read 0. Reset value 0x70 (V is 0 at reset).
- c2 TTB, c3 DACR, c5 FSR, c6 FAR: as ARMv4. FSR and FAR change only on
  data aborts (ZAP also wrote them on uncached accesses); an external
  abort reports status 0b1000. A prefetch abort does not change them.
- c7: the ARM925T operations: c7,c7,0 (flush I+D), c7,c5,0 and c7,c5,1
  (flush I; the entry form flushes the whole I-cache), c7,c6,0 (flush D),
  c7,c10,0 (clean D), the single-line D operations by address (c7,c6,1,
  c7,c10,1, c7,c14,1) and by index (c7,c6,2, c7,c10,2, c7,c14,2, TI operand:
  set from bit 4, way in bit 31), c7,c10,4 (drain write buffer) and
  c7,c13,1 (prefetch I line) as no-ops, c7,c0,4 wait for interrupt. Any
  other c7 operation cleans and flushes both caches. Cache operations reset
  I_max/I_min, as QEMU does.
- c8: flush I, D or both TLBs; the entry forms flush the whole TLB.
- c10 TLB lockdown: stored and read back, no effect.
- c13 FCSE PID: bits 31:25.
- c15 (TI): configuration (c15,c1,0, bits 7:5 and 2:0), I_max (c15,c2,0),
  I_min (c15,c3,0), thread ID (c15,c4,0), wait for interrupt (c15,c8,2,
  and c15,c8,0 as on QEMU). Status (c15,c8,0 read) and everything else in
  c4, c9, c11, c12, c14 and c15 read 0 and ignore writes.
- MCR/MRC from User mode, to a coprocessor other than CP15, CDP, LDC and STC
  are UNDEFINED. A CP15 operation starts only after every older instruction
  has retired, and the instruction stream is fetched again after it, so
  code after a cache, TLB or MMU change runs with the new state.

Exceptions and modes:

- Control bit V moves the vectors to 0xFFFF0000.
- Alignment faults with bit A: word accesses (LDR, STR, LDM, STM, SWP,
  Thumb loads and stores) not on a word boundary and halfword accesses not
  on a halfword boundary abort with FSR 0b0001 and FAR = the address;
  nothing is transferred and the base is not written back. With A clear,
  unaligned LDR and SWP rotate (ARMv4), STR and LDM/STM ignore the low bits.
- The Thumb SWI and undefined-instruction exceptions return to the next
  instruction.

Instruction set:

- ARMv5 instructions are UNDEFINED: CLZ, BLX (both), BKPT, QADD and
  friends, the 16-bit multiplies, LDRD/STRD, PLD, the "2" coprocessor
  forms, anything with condition NV; Thumb BLX and BKPT.
- An UNDEFINED instruction traps only if its condition passes.
- PSRs have only NZCV, I, F, T and the mode; Q and the reserved bits read 0.
- Interworking as ARMv4T: only BX changes state (POP {pc} and LDR pc do
  not).
- The Thumb BL pair is executed as two instructions, as on the ARM9TDMI
  (each half can be interrupted; a lone second half works).

Memory system:

- Write-through pages (C=1, B=0): stores go to memory at once (through the
  store queue when control bit W is set) and update a
  line that hits; no allocation on a store miss (ZAP treated every
  cacheable page as write-back).
- Single-line D-cache operations (above), used by the Symbian kernel's
  index loops and by drivers for DMA buffers.
- With the MMU on and a cache off, uncached accesses use the physical
  address (ZAP put the virtual address on the bus).
- With the MMU off and the I-cache on, instruction fetches are cacheable,
  as on the ARM920T family (ZAP cached nothing with the MMU off); data
  accesses stay uncached. The firmware's bootstrap runs this way (control
  0x1272 from its first instructions). Uncached, its flash code took about
  20 clocks an instruction, and its delay loops, which count instructions,
  ran about 15 times longer than on the phone.

Bugs fixed in the parts that came from ZAP (found by the tests; fixes to
ZAP's own pipeline, which is gone, are in git history):

- Fine page tables were walked with the coarse layout.
- Page faults reported the wrong domain.
- The CP15 register array had 14 entries, so writes to c14/c15 went out of
  range; the I- and D-cache line-size parameters were swapped (harmless
  while they are equal).
- A load that misses the D-cache is acknowledged at once and its register
  written when the line arrives; that write took the whole word, so byte,
  halfword, signed and unaligned loads that missed returned the wrong
  value (found by the boot bench: the bootstrap's integrity check reads
  the stored digest with LDRB from flash). The D-cache keeps the load's
  format with the miss and applies it (`arm925t_load_format.svh`).
- Instruction fetches were permission-checked as User mode whenever the
  data side's LDRT/STRT flag was set (found by the boot bench: the kernel
  took a prefetch abort in a privileged-only section). Fetches are
  checked in the current mode.
- A cache line write-back could change its address in the middle of the
  burst (found by the bench's bus checker).
- A records the effective privilege for each data access. User mode
  and the unprivileged forms such as LDRT and STRT select user access.
  A replay keeps that bit even if a younger MOVS PC or MSR changes
  the mode. The flash driver's FIQ handler writes to a privileged
  section and returns to user mode two instructions later. See
  `fiq_perm.S` and `mmu_sect.S`.

Timing changes in the caches (no change in behaviour; the first two cost
cycles):

- Registered bus responses: both cache state machines latch the bus
  acknowledge, error and data of an uncacheable access and complete it in
  a new state (UNC_DONE) one cycle later, so that the bus acknowledge is
  not in the same cycle as the pipeline stall. One more cycle per
  uncacheable access.
- A load that missed the D-cache writes its register in a new state
  (UNLOCK_WR) from a latched value instead of straight from the line
  buffer. One more cycle per load miss.
- The end of a D-cache line fill (2026-11-16). A request that waits for a
  fill (the next miss, or a store to the line being filled) used to be
  looked up again twice after the line was written: by the cache in three
  restore states (RELOOKUP0-2) and then by the CPU for three more clocks
  (its RETRY states), eight clocks from the write to the request's
  acceptance. Now the cache keeps the waiting request on its lookup and
  compare addresses during the fill; when the request has waited through
  the three clocks before the first idle clock, the response in that clock
  is its own and includes the new line (the RAMs' same-edge write bypass),
  the cache says so (`o_fill_kept`) and the CPU presents the request there:
  two clocks from the write (UNLOCK_REG, UNLOCK_WR, accepted). A request
  that arrived in the last two busy clocks is held one or two clocks more
  instead of the CPU's three. A sequential walk of loads (`make -C sim
  dfill`, 16 KB D-cache) costs 19.3 clocks a line where it cost 25.3; a
  load whose word is used at once 20.3 (25.3). A walk that leaves every
  line dirty is unchanged (41.4, was 42.1): there the SDRAM decides, its
  first read word comes 23 clocks after the request when a written-back
  line went before it, 8 otherwise. Since 2026-11-19 the memory bus reads
  ahead (`rtl/upp/upp_bus.sv`): a fill of the 16 bytes behind the last one
  read comes from its read-ahead line, the first word after 2 clocks and
  one a clock, and the walk costs 17.8 clocks a line, the load whose word
  is used at once 16.8.

## Differences from a real ARM925T

Functional:

- Replacement is the TI925T's fixed LRU (TI SPRU671; the control
  register's RR bit reads zero), one bit per set. Index operations take
  the TI operand (set in bits 11:4, way in bit 31): with TI configuration
  C clear they act on both ways of the set, with C set on the named way.
- No cache lockdown (c9 reads 0, writes ignored).
- Turning a cache off invalidates it (the valid bits are cleared while the
  cache is disabled). Dirty D-cache lines are lost if the D-cache is turned
  off without cleaning it first; the ARM925T keeps them.
- Store misses and the write buffer (since 2026-11-09, `arm925t_store_queue.sv`):
  with control bit W set and the MMU on, a write-back store miss is posted
  to a 16-entry queue of permission-checked physical writes and
  allocates no line, as on the TI925T (read-allocate in TI SPRU671,
  Table 1). Write-through stores (hits update their line as well) and
  bufferable uncached stores (C=0, B=1) are posted too (Table 2). The
  queue drains in order ahead of any later fill, table walk or
  maintenance write, c7,c10,4 waits for it, and a bus error on a posted
  write is dropped. The queue now holds 16 words, near the 16 to 17
  measured on the phone. The data, byte enables and address share an
  MLAB entry. Reads bypass the pending write and the last committed
  word to handle RAM collisions. An uncached SWP stays synchronous.
  A store miss whose victim is a dirty copy of the same physical line
  cleans and fills as before. With W clear a store miss
  [allocates a line](consults/2026-10-23-codex-walloc-report.md).
  `store_queue_tb.sv`, `walloc_posted_rtl.S` and `buffer_modes.S` cover
  the queue and its ordering. The allocation tests
  (walloc, dstore, dcsize, dhold, dhum) run with W clear.
- The TLBs are a buffer per page size instead of the ARM925T's 64-entry
  fully associative TLBs (measured on the phone: 64 entries on each
  side): sections, large and tiny pages direct-mapped,
  small pages set-associative (since 2026-11-15). With one way, two small
  pages 1 MB apart evicted each other at every access, a two-level walk
  each time, and EKA1's chunks start on megabyte boundaries, so pages at
  the same offset in two chunks did exactly that: the phone's 2D drawing
  ran at 60 to 85 % of a real phone's rate depending on where its buffers
  lay (test `arm9_tlb_assoc_rtl`). The other three buffers can still do
  it (two sections 64 MB apart share an entry; not measured in the
  firmware). The instruction side walks a page twice
  after a miss (the next fetch address is checked against the entry from
  before the install). TLB lockdown has no effect.
- An external abort on a cacheable line fill or write-back is ignored (the
  line is filled with the data returned). External aborts on uncached
  accesses and table walks are reported.
- The value stored by STR and STM for the PC is the instruction address +
  8 (as QEMU). This is IMPLEMENTATION DEFINED; the ARM7TDMI and, most
  likely, the ARM9TDMI store + 12.
- Other UNPREDICTABLE cases are this CPU's own, not the ARM9TDMI's: LDM/STM with an
  empty register list, STM with writeback and the base in the list but not
  first, misaligned LDRH/LDRSH with A clear (not rotated as on the
  ARM7TDMI), register-specified shifts with the PC as an operand (not
  + 12), data-processing tests with Rd = 15 (no mode change). These are the ARM7TDMI-specific
  checks of gba-tests that are skipped (Verification).
- Instruction fetch runs further ahead: along predicted paths and up to
  the fetch queue's depth, the ARM9TDMI only the next two
  instructions. With the I-cache off (or an uncached code page) these
  fetches reach the bus, so memory past the end of the executed code can
  be read. Harmless for memory; a read-sensitive device register would
  have to sit right after uncached code to be affected.
- No CP14 (debug communications channel): its MRC/MCR are UNDEFINED. No
  EmbeddedICE, JTAG or ETM.
- Big-endian mode is not available (B reads 0).

Timing (instructions take this pipeline's cycle counts, not the
ARM9TDMI's; see The pipeline above for where the exact counts are kept):

- Eight stages with a branch predictor instead of five without: a
  correctly predicted branch costs one issue slot, a mispredicted or
  unpredicted one a refill of the front end (the ARM9TDMI: three cycles
  for every taken branch).
- Multiplies take a fixed number of clocks; there is no early termination
  by operand size.
- The wait of an instruction that uses a load's value is this pipeline's,
  not the ARM9TDMI's one or two interlock cycles.
- A line is fetched in full on a miss; a store that is not posted (W
  clear, or C=0 B=0) waits until the bus acknowledges it.

Measured on a real N-Gage QD (2026-11-30). `tools/phoneprobe` builds
QDProbe, a program for the phone's menu that times loops against the
64 Hz tick. The core column below is historical. It uses the same file on
NGage_20261128.rbf with CPU caches set to Real and the older four-entry
store queue. The results are in `tools/phoneprobe/results`, and
`report.py PHONE CORE` prints them side by side. In clocks, the loop's
own instructions taken off; the full table and the method are in
docs/PROGRESS-LOG.md (2026-11-30):

| | phone | core |
|---|---|---|
| Taken branch | 3 | 1 predicted, 7 mispredicted |
| bl and return | 6 | 2 |
| ldr pc | 5 | 3 |
| add pc, pc, register | 3 | 10 (rarely predicted) |
| MUL | 2 + m, m = 1 to 4 by the multiplier's significant bytes | 2 |
| UMULL, SMULL | 3 + m | 2 |
| ldr and an add that uses it | 3 | 3.75 |
| ldr and an add that does not | 2 | 3.5 |
| ldrb or ldrsh and an add that uses it | 4 | 3.75 |
| stm of 8 and ldm of 8 | 17 | 16 |
| I line fill | 16.3 | 8 to 9 after the line before it, 21 to 22 otherwise |
| D line fill from SDRAM, same row | 20.4 to 20.9 | 13.6 to 17.5 |
| D line fill from SDRAM after a row change | 28.5 | 22.9 |
| D line fill from flash | 46 | 10.8 |
| Store to SDRAM, sustained | 6.1 a word | 3.1 a word |
| Write buffer | 16 to 17 words | 4 to 6 words |
| Dirty line's write-back | 32 | 8.5 to 13.6 |
| TLB entries, data and code | 64 and 64 | no miss up to 384 and 120 pages |
| TLB miss | about 30 (the data side 45 in one of two runs) | not measured |
| User::TickCount in a loop | 57.7 | 74.0 |
| Mem::Copy of 64 bytes | 116.5 | 195.0 |

What the phone showed beyond the table:

- The cache geometry is the ARM925T's in every figure (8 KB and 16 KB,
  2 ways, 16-byte lines), and the clock is 104 MHz.
- A store allocates no line, and a load after it still misses, as here
  with W set.
- The phone completes the fill of a line it fetched behind a taken
  branch. This CPU does not.
- Three lines in one D set miss every time on the phone, as with this
  CPU's LRU. Three lines in one I set miss two times in three on the
  phone (random replacement gives that) and every time here.
- The TLBs behave as 64 entries with random replacement: no miss up to
  64 pages, a gradual rise after.

Open in the core's own figures (not traced yet): 17 and 24 loads 1 KB
apart cost 31.7 and 56.9 clocks a load where 16 and 32 cost 25.1; a load
followed by an add that does not use it costs 1.5 clocks more than the
two instructions; the jump by a register is predicted in one layout
only.
- CP15 operations wait for older instructions to retire.
- Memory is the MiSTer's: SDRAM and flash-in-DDR3 timing, not the
  phone's (docs/UPP_WD2.md).

SPMark04 on the board against a real N-Gage QD is the measure of the
whole: docs/PROGRESS-LOG.md, 2026-11-16.

## Verification

`make -C sim/cpu bins run` assembles the tests and runs them on the RTL
here; `make -C sim/cpu all` runs them on the Verilator machine instead
(`remote`), runs QEMU (`qemu`) and compares (`diff`). `make -C sim/cpu
units` runs the unit benches of the pipeline's parts and the proofs: the
D-cache's lock summary, the cache metadata against its last reviewed
form at 32 KiB, and
the checks of the timing changes of 2026-12-02 below.
Results land in `sim/cpu/build/`.

The timing changes of 2026-12-02 (docs/PROGRESS-LOG.md) each have a
check in `sim/cpu/units` that holds the changed part against the part
before the change, read from git at 631b6a0, in every clock:

- `valid_group_miter.py`: the cache unit with its valid flags by groups
  of sixteen, eight and four sets, its dirty writes in their new order
  and the RAMs' write enables, against the unit before: every output and
  the registered metadata, the D-cache's and the I-cache's configurations,
  each at 32 KiB for 600,000 clocks of random requests including resets.
  The reference RAM still gates writes with its read enable. The
  instruction cache model presents a write strobe only when a
  request can proceed. The core checks this during instruction fills.
- `fetch_queue_miter.py` and `return_stack_miter.py` compare fetch and
  prediction with the earlier designs for three million clocks each.
  The fetch check compares every queue slot, the head, the pointers
  and all outputs. The separate fetch test
  exercises a short-tag alias through backpressure, retry and redirect.
- `btb_payload.py`: the execute stage's sources differ from the ones
  before in nothing but where the seven training fields are assigned; a
  yosys proof that, from any state, after one clock `o_btb_update` high
  means the fields equal registers loaded under A's finish as before; and
  two predictors on the same inputs, one with its training fields
  scrambled in every clock without an update, equal in every output.
- `mmu_en_copy.py`: a yosys proof that CP15's two MMU enable registers
  are equal after any clock from any state.

Each counts the cases its change could break and fails without them, and
each was tried against faults put into the changed part (the log lists
them). `sim/harness/mdi_miter.py` (`make -C sim mdi-miter`) does the same
for `upp_mdi`'s running flag, and the peripheral bench asserts the flag
against the control word in every clock.

Every build and test uses two 32 KiB caches. The reference RTL used by
the cache tests is also fixed at 32 KiB per cache. The D-cache checks
keep the 256 firmware-visible indices per way.

### Bench

`sim/cpu/tb/tb_cpu.sv` instantiates the wrapper (the generated netlist by
default, `RTL=sv` for the SystemVerilog; the RAM models of `sim/stubs`
with either) with probes into the writeback stage. `sim/cpu/tb/main.cpp` provides 16 MB of RAM at 0, 64 KB at
0xFFFF0000 (high vectors), bench registers at 0xF0000000 (console, stop,
interrupt lines and timers, cycle and instruction counters, a fixed-latency
override) and a bus error everywhere else. It answers the bus after a
random latency (`--lat MIN:MAX`; every test runs at 0:0, 0:3 and 2:9) and
checks the protocol: a request must stay unchanged until acknowledged, and
a burst must continue at the next word. It writes a retirement trace (one
line per instruction or exception with the registers after it) and the
signature area.

Each test (`sim/cpu/tests/*.S`, with `crt0.S` and `test.inc`) checks its
own results (a failed CHECK ends the test with its number) and records
checkpoints (all registers and the CPSR) in the signature.

### Pipeline diagnostics

Use the CPU bench to check instruction results, bus handshakes and
pipeline interlocks. At zero extra waits, the tests with cycle models
check the exact stall and forwarding behaviour of short sequences.
At `0:3` and `2:9` they also exercise variable memory latency.
`arm9_texel` records every pixel on two passes for comparison with QEMU.

The simulated caches hold 32 KiB each. Warm loops and synthetic
bus waits can mask or exaggerate a change in game performance. Run the
[ported kernels](../tools/phonebench/build.sh) on MiSTer with QDBench.
Use the same app on the QD for a phone comparison. Check
[SPMark04](PROGRESS-LOG.md#2026-12-08-the-branchs-speed-beside-masters-on-the-board-and-in-simulation),
[QDProbe](PROGRESS-LOG.md#mister-and-n-gage-qd) and representative games
on hardware. Use Quartus reports for setup and hold slack.

### Directed tests

- `alu`, `shift`, `mul`: data processing, the barrel shifter, multiplies.
- `ldst`, `ldm`: loads and stores of every size and addressing mode;
  LDM/STM in every mode, user bank, exception return, base-restored data
  aborts part-way through.
- `modes`, `exc`, `irq`: PSRs and banked registers, SWI and undefined
  instructions (which coprocessor instructions trap), IRQ and FIQ entry,
  masking, nesting, interrupts in Thumb state, a long computation
  interrupted hundreds of times.
- `thumb`: every Thumb format, interworking, BL, SWI and UND from Thumb;
  SP-relative stores read back through another register and the other way
  round.
- `bpred`: a MOV PC, LR that shares a branch-predictor entry with a taken
  branch, called by a conditional BL predicted not taken.
- `tbl_irq`: Thumb BL pairs interrupted at every cycle offset (also
  between the halves), the handler returning as the Symbian kernel does
  (a CP15 write, then LDM ^ with the PC).
- `fiq_movs`, `fiq_perm`: FIQ at every point around the kernel's MOVS PC,
  LR mode switch (the FIQ bank checked), and a privileged FIQ handler
  doing the flash driver's stores to a privileged-only section followed
  by MOVEQS PC, LR back to user mode.
- `cp15`, `v5und`, `align`, `rtl_misc`: CP15 as the firmware uses it, the
  ARMv5 instructions that must trap, alignment faults, and ARM925T details
  QEMU does not model (control register read-as values, PID masking,
  rotated unaligned loads, high vectors, the lone Thumb BL suffix, wait for
  interrupt).
- `mmu_sect`, `mmu_page`: sections, coarse and fine tables with all page
  sizes, domains, permissions with S and R, user-mode accesses, every fault
  type with FSR and FAR, prefetch aborts, LDRT/STRT from a privileged-only
  code section.
- `icache_rtl`, `dcache_rtl`: three lines of one set, code run in turn
  and rewritten behind the cache, or data dirtied in turn and read back
  through an uncached alias; what the cache still holds shows the two
  ways and the LRU choice, and the D-side's index operations act on the
  named way.
- `iprefetch_rtl` (written for the removed I-cache prefetch; it still
  checks the I-cache's sequential and invalidate behaviour): sequential code over 32 lines
  (cold, warm, backward; an execution-bound variant), a branch away from a
  prefetched line, the I-cache invalidates (all and by MVA) with code
  rewritten behind the buffer, and sequential code across a 4 KB page end
  into a page mapped elsewhere (poison at the contiguous address) and up to
  an unmapped page. Exact results, loose cycle shape.
- `dcsize_rtl` checks both ways of all four D-cache sets behind a single
  firmware index, including clean, invalidate and the kernel’s index sweep.
- `cache`, `cache_rtl`: 64 KiB through the 32 KiB D-cache (evictions and
  write-backs), bytes and halfwords in cached lines, loads of every size
  and unaligned loads that miss, LDM/STM across lines,
  clean and flush by VA and by index with uncached aliases, write-through
  pages, self-modifying code; and what only the RTL can show (dirty data
  stays in the cache until cleaned, line operations touch only their line,
  the I-cache keeps old code until flushed, also with the MMU off).

### Random tests

`sim/cpu/tools/gen_random.py --seed N` writes a seeded random ARM program
(`randN`): data processing with every opcode, condition, S bit and operand
form, multiplies, loads and stores of every size and addressing mode,
LDM/STM, SWP, MSR/MRS and short branches, with checkpoints every 20
instructions. With `--thumb` (`trandN`) it writes a Thumb program: formats
1-5 (shifts, add/subtract, 8-bit immediates, the 16 ALU operations, the
high-register forms), loads and stores of every size with immediate and
register offsets, PUSH/POP, LDMIA/STMIA, ADD Rd, PC and conditional
branches, with checkpoints through an ARM veneer. With `--cache`
(`crandN`, `ctrandN`) the program runs with the MMU on (RAM identity-mapped,
write-back) and both caches enabled, so the same mix hits and misses. The
programs check nothing themselves; the RTL and QEMU (which has no caches)
must agree. Seeds 1-8 of all four kinds run by default (`RAND_SEEDS=...`
for more).

### gba-tests

The ARM and Thumb suites of jsmolka/gba-tests (MIT; the test bodies are in
`sim/cpu/ext/gba-tests`, unmodified) are translated from FASMARM syntax by
`sim/cpu/tools/fasm2gas.py`, with a driver for this bench that records
failures and carries on. The translation was checked against upstream's
prebuilt ROMs: the same 1813 ARM words and 1052 Thumb halfwords, apart
from two padding halfwords.

161 of the 183 ARM tests and 101 of the 109 Thumb tests run; the rest test
ARM7TDMI behaviour that ARMv4 leaves UNPREDICTABLE or IMPLEMENTATION
DEFINED, or need GBA memory (`GBA_SKIP_*` in `sim/cpu/Makefile`):

- ARM 224, 225: PC as an operand with a register-specified shift.
- ARM 234, 235: CMP with Rd = 15 (QEMU makes it UNDEFINED).
- ARM 356, 510: the stored PC (+ 12 on the ARM7TDMI).
- ARM 362: a load from 0x80000000 (no memory there on the bench).
- ARM 408, 409; Thumb 211, 212, 219: misaligned halfword loads.
- ARM 513-515, 530-532; Thumb 227-229: empty register lists.
- ARM 522-529; Thumb 230, 231: STM with the base in the list, not first.

`gba_arm` and `gba_thumb` run on the RTL only. `gba_arm_q` and
`gba_thumb_q` also leave out the unaligned word accesses QEMU aborts on
(ARM 354, 355, 407, 452, 508; Thumb 204, 216, 221, 225, 233) and are
compared with QEMU. armwrestler was not used: it has no licence.

### Comparison with QEMU

`sim/cpu/qemu/run.sh` runs each binary on QEMU's ti925t (`-M none`, 16 MB
of RAM at 0, nothing else, so everything else is an external abort, as on
the bench). GDB, connected through QEMU's stub on a pipe, stops at the halt
loop and dumps the signature area. QEMU also logs every instruction with
the registers before it (`-d exec,cpu,nochain`, one instruction per
translation block). `tools/cmp_sig.py` compares the signatures word by
word; `tools/cmp_trace.py` turns both logs into (PC, registers before)
lists and compares them instruction by instruction. It folds interrupts
and prefetch aborts into the next instruction, treats a Thumb BL pair as
one instruction (QEMU runs it as one, except when the first half is the
last halfword of a 1 KB page), skips registers still waiting for a
background load, and ignores PSR bit 8 and the flags until both first
agree.

Tests tagged `@@ qemu: no` (bench registers, interrupts, high RAM,
ARM925T details) run on the RTL only. QEMU's ti925t differs from the
ARM925T in ways the compared tests avoid: every unaligned word access
aborts even with A clear; c13 adds the unmasked PID; CP14 reads return 0;
PSRs carry the ARMv6 A bit; the second half of a Thumb BLX pair executes.

### The real boot code

Until the release of 2026-11-28 the firmware's boot also ran on the CPU
alone, against a copy of the reference model's devices in the bench
(`sim/cpu/tb/ngage.h`, `--machine ngage`), device access for device access
against the model. That bench booted the firmware with the stand-in for
the cellular software and was last run in October 2026: its copy of the
devices has neither the flash scrambler nor what the unmodified firmware
needs, and its make targets are gone with the stand-in. `tb/ngage.h` and
the option are still in the bench's sources (docs/TODO.md). The firmware
now boots on the whole core, below, and the model that it is compared
with runs the same unmodified images.

- `make -C sim/cpu boot-model` builds the model from git HEAD on the
  Verilator server (`sim/cpu/model/build_linux.sh`: the steps of
  `model/build.sh` for Linux) and runs it on the flash images with the
  release's C: and PMM (`sim/cpu/model/run_model.sh`: `-icount
  shift=4,sleep=off`, RTC at 2004-06-01 12:00:00) with a QEMU plugin
  (`sim/cpu/model/trace_plugin.c`) that logs every device access,
  interrupt and exception, and instructions in a window if asked
  (`MODEL_TRACE=start=N,count=M`).

### The whole core

`sim/harness/coreboot_main.cpp` (`make -C sim coreboot`, on the Verilator
server) runs `NGage.sv`'s `emu` with everything in it: the CPU, the memory
system with the SDRAM chip model and the DDRAM port model, the UPP
peripherals, the LCD and the keypad. The flash images (`tools/mkimage.py`)
go into DDR3 and are marked loaded with a one-word ioctl download each, as
the OSD's load does; an MMC image sits on SD slot 0; MiSTer's RTC is set
to 2004-06-01 12:00:00. The bench writes the LCD picture as a PNG each
time it changes, the audio output as a WAV, the kernel's STI text,
and with `--devlog` every device access and every interrupt and exception
in the plugin's format. `--keys` plays a key script (simulated seconds).

Here the peripherals run in real time (104 MHz clocks), while the model's
time follows its instruction count, so interrupts land on other
instructions. `cmp_dev.py` is exact up to the first timer interrupt that
lands elsewhere; after that `sim/cpu/boot/cmp_flow.py` compares what does
not depend on it: the synchronous exceptions (SWIs, aborts) in order, the
device accesses outside the interrupt controller, timers and CBUS in
order, and the writes per device block.

### Results

The state at the release of 2026-11-16 (docs/PROGRESS-LOG.md), and again
after the renaming of 2026-11-18, which changed no logic:

- The CPU suite: every test at three bus latencies on the generated
  netlist and on the SystemVerilog sources (which checks the sv2v
  conversion), all passing; the tests QEMU can run agree with it in
  signature and instruction by instruction.
- The unit benches and proofs of `sim/cpu/units`.
- On the whole core: `make test` (the device benches and the top),
  `make -C sim flashcopy` and `dfill` (the CPU running the flash driver's
  copy loop and a line-fill walk against the memory system; both end on a
  fixed clock count, which changes with any change in the CPU's cycle
  behaviour), and `hps-read-test`.

## FPGA resources and timing

[Quartus 17.0.2 Lite on GitHub](https://github.com/jakesjews/NGage_MiSTer/actions/runs/49224044635/job/151432127116)
met 104 MHz on `69654ae9` with seed 133. The December 14 release has
+0.008 ns setup slack at slow 100 °C and +0.058 ns at slow −40 °C.
Worst hold across all corners is +0.065 ns. The fit uses 32,921 ALMs,
41,471 registers and 426 of 553 M10Ks. Keep the tested menu version
string when reproducing the fit. Changing it can change placement
and timing. See [Building](BUILDING.md#the-core).

### Earlier fits

- Before the 4.03 card and date changes, [seed 6 on `96749cf`](https://github.com/jakesjews/NGage_MiSTer/actions/runs/49172151286)
  had +0.034 ns worst setup, +0.066 ns worst hold, 32,953 ALMs,
  41,485 registers and 426 M10Ks.
- NGage_20261208.rbf (seed 50 of the ten of pull request
  18, GitHub's build of 2026-12-08: one cache size, the date converter
  over three clocks, the walk gate, a 32 KB flash read cache and the
  peripherals' held decodes; docs/PROGRESS-LOG.md): worst setup slack
  -1.205 ns at the slow 100C corner and -1.221 ns at slow -40C against
  104 MHz, with 902 and 569 failing endpoints. Hold slack is positive at
  every corner (0.054 ns at the least). 37,039 ALMs (88 %), 43,230
  registers, 382 of 553 M10Ks.
- Its sources' forty seeds, worse of the two slow corners: -1.97 ns on
  average (-1.38 to -2.81), 3,748 failing endpoints and -1,699 ns of
  negative slack a fit at slow 100C. The sources before the pass
  (631b6a0), twenty seeds built the same day: -2.51 (-1.95 to -3.11),
  6,801 and -3,630; on the twenty seeds both have, -1.94 against -2.51.
  36,514 ALMs (36,565 before), 41,726 registers (42,563), 481 M10Ks
  (469: the caches' valid RAMs). A copy of either tree with one unread
  register more, another netlist of the same logic, moves its mean by up
  to 0.25 ns; every copy of the changed tree stays ahead of every copy
  of the one before, by 0.3 ns at the least. The same Quartus under Wine
  on a Mac puts the two trees level (-2.16 against -2.09 over eight
  seeds), with the changes' own path groups gone there too.
- The release before, NGage_20261128.rbf since 2026-11-30 (seed 90 of
  forty, GitHub's build of b81f6bb on 2026-11-28, with the sound stream's
  first buffer taken): -1.706 ns at the slow 100C corner and -1.533 ns
  at slow -40C, hold 0.012 ns at the least, 37,482 ALMs.
- The file it had replaced under the same name (seed 160, GitHub's build
  of bf506ab on 2026-11-28, without the sound fix): -1.600 ns and
  -1.629 ns, hold 0.115 ns at the least, 37,270 ALMs (89 %), 469 of 553
  M10Ks.
- The release of 2026-11-20 (seed 31337, before pull request 10
  and the cache setting): -1.148 ns and -1.321 ns; sixteen seeds of its
  sources lay between that and -1.988 ns. 33,938 ALMs.
- With pull request 10 (2026-11-27, sixteen seeds): -1.621 to -2.148 ns at
  the worse corner, 36.2 k ALMs, 423 of 553 M10Ks. With the caches built
  at 32 KB for the menu's choice (the same sixteen seeds, then twenty
  more built on the 28th): -1.629 to -2.786 ns, mean -2.17 against -1.86
  for the sixteen and -2.18 for the twenty; three of the thirty-six are
  above -1.8 ns. 37.3 k ALMs (89 %), 469 M10Ks. The larger caches' own
  paths join the worst: the D-cache's valid flags (a flag for four sets,
  read through a 256:1 multiplexer from the W address) and its data RAM's
  byte enables.
- Those earlier fits missed 104 MHz. The D-cache result, translation,
  CPU bus address and peripheral writes to DMA accounted for many of
  the failing paths. The progress log records the experiments on
  2026-11-09, 2026-11-16 and 2026-12-02.

## Plan for the timing-fidelity pass

The goal is ARM9TDMI cycle counts at 104 MHz, without changing behaviour.

1. Cycle-cost model: a table of ARM9TDMI cycle counts per instruction
   class from the ARM9TDMI TRM (data processing 1, +1 with a register
   shift, +2 when it writes the PC; loads 1 plus the load-use interlock;
   LDM/STM by register count; multiplies by operand size; branches 3;
   exception entry), plus the ARM925T's memory side: cache misses with
   16-byte line fills at the UPP_WD2 memory timing, and the write buffer.
   The phone's own figures for all of these were measured on 2026-11-30
   (the table under Differences from a real ARM925T): they are the
   model's numbers, in place of the manuals'.
2. Clock-enable throttling: a cycle accountant beside the writeback stage
   adds up the ARM9TDMI cost of each retired instruction, and the core
   runs with a clock enable that holds it (all stages, and the bus
   interface's view of time) whenever it is ahead of the accumulated
   ARM9TDMI time. Where the pipeline is faster it waits; where it is
   slower (mispredicted branches) the debt is paid back later. The
   peripherals see accesses at times close to the real phone's.
3. The core uses the phone's two-way LRU policy. The 32 KiB caches
   can keep more code and data resident than the phone. CP15 still
   reports the phone's geometry. Disabling a cache discards its contents.
4. Measure with QDProbe against the phone's result
   (`tools/phoneprobe/results`) and against known firmware timing loops
   (the boot's delay loops, the kernel's tick calibration), then tune.

## Remaining gaps

- No cache or TLB lockdown; cache disable discards the D-cache contents;
  external aborts on line fills are lost. The section, large-page and
  tiny-page TLBs are direct-mapped; the instruction side walks twice a
  miss.
- Stored PC is + 8 (probably + 12 on the ARM925T).
- Cycle timing is this pipeline's, not the ARM9TDMI's (see the plan
  above).
