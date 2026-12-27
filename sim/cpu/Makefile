# SPDX-License-Identifier: GPL-3.0-or-later
#
# CPU bench: directed ARM/Thumb tests run on the arm925t RTL (Verilator) and
# on QEMU's ti925t, with the results compared. docs/CPU.md describes it.
#
#   make bins      assemble the tests (needs arm-none-eabi binutils)
#   make model     build the Verilator model from rtl/cpu
#   make run       run every test on the model, at several bus latencies
#   make qemu      run the tests on QEMU (needs qemu-system-arm and GDB)
#   make diff      compare signatures and traces of RTL and QEMU
#   make remote REMOTE=host   build tests here, run the RTL over SSH,
#                             then fetch the results
#   make all       bins, run (remote if REMOTE is set), qemu, diff
#   make T=alu ... restrict to some tests
#   VEXTRA=..      extra Verilator options (with MODEL_DIR=... for a model
#                  of its own)
#   RAND_SEEDS=..  the random tests rand<seed>, trand<seed> (Thumb) and
#                  crand/ctrand<seed> (caches on), tools/gen_random.py
#   gba_*          jsmolka/gba-tests (ext/gba-tests), translated by
#                  tools/fasm2gas.py; GBA_SKIP_* lists the tests left out
#
# Test tags (lines in the .S file):
#   @@ qemu: no        the test needs the bench (bench registers, interrupts,
#                      high RAM) or relies on ARM925T behaviour QEMU lacks
#   @@ qemu: irq       WFI test's BENCH IRQ protocol via qemu/irq.py (ARM926)
#   @@ trace: no       compare only the signature with QEMU, not the trace
#   @@ bench: ARGS     extra arguments for the bench (Vtb_cpu)
ROOT      := $(abspath ../..)
HERE      := $(ROOT)/sim/cpu
BUILD     := $(HERE)/build
RESULTS   ?= $(BUILD)/rtl
SIM       := $(ROOT)/sim/verilator.sh
CROSS     ?= arm-none-eabi-
QEMU      ?= qemu-system-arm
GDB       ?= $(CROSS)gdb
PY        := python3 -I
RDIR      ?= .cache/NGage_MiSTer/cpu
LATS      ?= 0:0 0:3 2:9
JOBS      ?= 8
SHELL     := bash

RAND_SEEDS ?= 1 2 3 4 5 6 7 8
RAND_TESTS := $(foreach s,$(RAND_SEEDS),rand$(s) trand$(s) crand$(s) ctrand$(s))
# jsmolka/gba-tests (ext/gba-tests, tools/fasm2gas.py); docs/CPU.md says
# why these are skipped. gba_arm/gba_thumb run on the RTL only; the _q
# versions also leave out the unaligned word accesses QEMU aborts on, and
# are compared with QEMU.
GBA_TESTS := gba_arm gba_thumb gba_arm_q gba_thumb_q
GBA_SKIP_arm    ?= 224 225 234 235 356 362 408 409 510 513 514 515 522 523 524 \
                   525 526 527 528 529 530 531 532
GBA_SKIP_thumb  ?= 211 212 219 227 228 229 230 231
GBA_QSKIP_arm   := 354 355 407 452 508
GBA_QSKIP_thumb := 204 216 221 225 233
ALL_TESTS := $(sort $(basename $(notdir $(filter-out %/crt0.S,$(wildcard $(HERE)/tests/*.S))))) \
             $(RAND_TESTS) $(GBA_TESTS)
T         ?= $(ALL_TESTS)
TB        := $(BUILD)/tests
MODEL_DIR ?= $(BUILD)/obj-docker
MODEL     := $(MODEL_DIR)/Vtb_cpu

ASFLAGS := -mcpu=arm9tdmi -mfloat-abi=soft -I $(HERE)/tests

.PHONY: all bins model run qemu diff remote boot-model clean units units-frontend units-decode units-execute units-proofs
.SECONDARY:
all: bins
	$(MAKE) $(if $(REMOTE),remote,run) qemu
	$(MAKE) diff

# Pipeline component checks use the core's sources and parameters, without QEMU.
units: units-frontend units-decode units-execute units-proofs

# The lock summary against its definition and the cache metadata against
# its last reviewed implementation (9037af9), over arbitrary inputs.
# The timing changes of 2026-12-02, each against the part before it (the
# sources of 631b6a0, read from git), in every clock:
#   the cache unit, with its valid flags by groups of sets and its dirty writes in their new order;
#   the predictor, with its return stack written a clock later;
#   the fetch stage, with its queue written a clock later;
#   the execute stage's training fields, loaded without A's finish.
# And CP15's two MMU enable registers against each other.
units-proofs:
	$(PY) $(HERE)/units/lock_summary.py
	$(PY) $(HERE)/units/metadata_miter.py
	$(PY) $(HERE)/units/valid_group_miter.py
	$(PY) $(HERE)/units/return_stack_miter.py
	$(PY) $(HERE)/units/fetch_queue_miter.py
	$(PY) $(HERE)/units/btb_payload.py
	$(PY) $(HERE)/units/mmu_en_copy.py

units-execute:
	$(SIM) $(HERE)/units/execute_leaves.sh
	$(SIM) $(HERE)/units/execute.sh
	$(SIM) $(HERE)/units/execute_cache.sh

units-decode:
	$(SIM) $(HERE)/units/decode.sh
	$(SIM) $(HERE)/units/decode_cache.sh

units-frontend:
	$(SIM) $(HERE)/units/run.sh
	$(SIM) $(HERE)/units/cache.sh

# ---------------------------------------------------------------- tests
bins: $(foreach t,$(T),$(TB)/$(t).bin $(TB)/$(t).lst)

$(TB)/crt0.o: $(HERE)/tests/crt0.S $(wildcard $(HERE)/tests/*.inc)
	@mkdir -p $(TB)
	$(CROSS)as $(ASFLAGS) -o $@ $<
$(TB)/%.o: $(HERE)/tests/%.S $(wildcard $(HERE)/tests/*.inc)
	@mkdir -p $(TB)
	$(CROSS)as $(ASFLAGS) -o $@ $<
# random tests (tools/gen_random.py), generated into the build directory
$(TB)/rand%.S: $(HERE)/tools/gen_random.py
	@mkdir -p $(TB)
	$(PY) $< --seed $* > $@
$(TB)/rand%.o: $(TB)/rand%.S $(wildcard $(HERE)/tests/*.inc)
	$(CROSS)as $(ASFLAGS) -o $@ $<
$(TB)/trand%.S: $(HERE)/tools/gen_random.py
	@mkdir -p $(TB)
	$(PY) $< --thumb --seed $* > $@
$(TB)/crand%.S: $(HERE)/tools/gen_random.py
	@mkdir -p $(TB)
	$(PY) $< --cache --seed $* > $@
$(TB)/ctrand%.S: $(HERE)/tools/gen_random.py
	@mkdir -p $(TB)
	$(PY) $< --cache --thumb --seed $* > $@
$(TB)/crand%.o: $(TB)/crand%.S $(wildcard $(HERE)/tests/*.inc)
	$(CROSS)as $(ASFLAGS) -o $@ $<
$(TB)/ctrand%.o: $(TB)/ctrand%.S $(wildcard $(HERE)/tests/*.inc)
	$(CROSS)as $(ASFLAGS) -o $@ $<
$(TB)/trand%.o: $(TB)/trand%.S $(wildcard $(HERE)/tests/*.inc)
	$(CROSS)as $(ASFLAGS) -o $@ $<
# gba-tests, translated into the build directory
GBA_DEP := $(HERE)/tools/fasm2gas.py $(wildcard $(HERE)/ext/gba-tests/*/*.asm) $(HERE)/Makefile
$(TB)/gba_arm.S $(TB)/gba_thumb.S: $(TB)/gba_%.S: $(GBA_DEP)
	@mkdir -p $(TB)
	$(PY) $< --set $* $(HERE)/ext/gba-tests --tag "qemu: no" --skip $(GBA_SKIP_$*) > $@
$(TB)/gba_arm_q.S $(TB)/gba_thumb_q.S: $(TB)/gba_%_q.S: $(GBA_DEP)
	@mkdir -p $(TB)
	$(PY) $< --set $* $(HERE)/ext/gba-tests --skip $(GBA_SKIP_$*) $(GBA_QSKIP_$*) > $@
$(TB)/gba_%.o: $(TB)/gba_%.S $(wildcard $(HERE)/tests/*.inc)
	$(CROSS)as $(ASFLAGS) -o $@ $<
$(TB)/%.elf: $(TB)/%.o $(TB)/crt0.o $(HERE)/tests/link.ld
	$(CROSS)ld -T $(HERE)/tests/link.ld -o $@ $(TB)/crt0.o $<
$(TB)/%.bin: $(TB)/%.elf
	$(CROSS)objcopy -O binary $< $@
$(TB)/%.lst: $(TB)/%.elf
	$(CROSS)objdump -d $< > $@

# ---------------------------------------------------------------- model
VFLAGS := --cc --exe --build --assert -j $(JOBS) -O3 --x-assign unique --x-initial unique \
          -Wno-fatal -Wno-lint -Wno-style \
          --top-module tb_cpu -CFLAGS "-O2 -std=c++17" $(VEXTRA)
CPU_SV := $(wildcard $(ROOT)/rtl/cpu/arm925t*.sv)
RAM_MODELS := $(ROOT)/sim/stubs/altsyncram.sv $(ROOT)/sim/stubs/altdpram.sv
RTL_SRC := +incdir+$(ROOT)/rtl/cpu $(RAM_MODELS) $(CPU_SV)
RTL_DEP := $(RAM_MODELS) $(CPU_SV) $(wildcard $(ROOT)/rtl/cpu/*.svh)

model: $(MODEL)
$(MODEL): $(SIM) $(ROOT)/sim/verilator.image $(RTL_DEP) $(HERE)/tb/tb_cpu.sv $(HERE)/tb/main.cpp $(HERE)/tb/ngage.h
	@mkdir -p $(MODEL_DIR)
	$(SIM) verilator $(VFLAGS) --Mdir $(MODEL_DIR) -o Vtb_cpu $(RTL_SRC) \
		$(HERE)/tb/tb_cpu.sv $(HERE)/tb/main.cpp

# ---------------------------------------------------------------- RTL runs
# Every test at every latency setting; the first setting's signature and
# trace are kept for the comparison with QEMU.
tag = $(shell sed -n 's/^@@ $(2): *//p' $(HERE)/tests/$(1).S)

run: $(MODEL)
	@$(SIM) make --no-print-directory run-tests MODEL="$(MODEL)" T="$(T)" LATS="$(LATS)" RESULTS="$(RESULTS)" TB="$(TB)"

# Run all tests in one container to avoid starting Docker per latency.
.PHONY: run-tests
run-tests:
	@mkdir -p $(RESULTS)
	@pass=0; fail=0; failed=""; \
	for t in $(T); do \
		bin=$(TB)/$$t.bin; \
		[ -f $$bin ] || { echo "$$t: no binary (make bins)"; fail=$$((fail+1)); failed="$$failed $$t"; continue; }; \
		src=$(HERE)/tests/$$t.S; [ -f $$src ] || src=$(TB)/$$t.S; \
		extra=$$(sed -n 's/^@@ bench: *//p' $$src); \
		first=1; \
		for lat in $(LATS); do \
			if [ $$first = 1 ]; then keep="--sig $(RESULTS)/$$t.sig --trace $(RESULTS)/$$t.trace"; else keep=""; fi; \
			log=$(RESULTS)/$$t.$${lat/:/-}.log; \
			if $(MODEL) --bin $$bin --lat $$lat --quiet $$keep $$extra > $$log 2>&1; then \
				pass=$$((pass+1)); \
			else \
				fail=$$((fail+1)); failed="$$failed $$t@$$lat"; \
				echo "$$t (lat $$lat): $$(tail -1 $$log)"; \
			fi; \
			first=0; \
		done; \
	done; \
	echo "RTL: $$pass passed, $$fail failed$${failed:+:$$failed}"; \
	[ $$fail = 0 ]

# ---------------------------------------------------------------- QEMU runs
qemu: bins
	@mkdir -p $(BUILD)/qemu
	@n=0; skip=0; bad=0; \
	for t in $(T); do \
		src=$(HERE)/tests/$$t.S; [ -f $$src ] || src=$(TB)/$$t.S; \
		if grep -q '^@@ qemu: *no' $$src; then skip=$$((skip+1)); continue; fi; \
		if grep -q '^@@ qemu: *irq' $$src; then \
			if QEMU=$(QEMU) $(PY) $(HERE)/qemu/irq.py $(TB)/$$t.bin $(BUILD)/qemu/$$t; then n=$$((n+1)); \
			else bad=$$((bad+1)); fi; continue; \
		fi; \
		tr=1; grep -q '^@@ trace: *no' $$src && tr=0; \
		if QEMU=$(QEMU) GDB=$(GDB) $(HERE)/qemu/run.sh $(TB)/$$t.bin $(BUILD)/qemu/$$t $$tr; then n=$$((n+1)); \
		else bad=$$((bad+1)); fi; \
	done; \
	echo "QEMU: $$n run, $$skip skipped (qemu: no), $$bad failed to run"; \
	[ $$bad = 0 ]

# ---------------------------------------------------------------- compare
diff:
	@ok=0; bad=0; badl=""; \
	for t in $(T); do \
		[ -f $(BUILD)/qemu/$$t.sig ] || continue; \
		r=0; \
		$(PY) $(HERE)/tools/cmp_sig.py --name $$t $(RESULTS)/$$t.sig $(BUILD)/qemu/$$t.sig || r=1; \
		if [ -f $(BUILD)/qemu/$$t.qlog ]; then \
			$(PY) $(HERE)/tools/cmp_trace.py --name $$t --bin $(TB)/$$t.bin \
				$(RESULTS)/$$t.trace $(BUILD)/qemu/$$t.qlog || r=1; \
		fi; \
		if [ $$r = 0 ]; then ok=$$((ok+1)); else bad=$$((bad+1)); badl="$$badl $$t"; fi; \
	done; \
	echo "RTL vs QEMU: $$ok agree, $$bad differ$${badl:+:$$badl}"; \
	[ $$bad = 0 ]

# ---------------------------------------------------------------- remote
# Only the local machine needs the ARM toolchain.
.PHONY: require-remote
require-remote:
	@test -n "$(REMOTE)" || { echo 'Set REMOTE to the SSH host.' >&2; exit 2; }

remote: require-remote bins
	ssh $(REMOTE) 'mkdir -p $(RDIR)/rtl/cpu $(RDIR)/sim/cpu $(RDIR)/sim/stubs'
	rsync -a $(SIM) $(ROOT)/sim/verilator.image $(REMOTE):$(RDIR)/sim/
	rsync -a $(RAM_MODELS) $(REMOTE):$(RDIR)/sim/stubs/
	rsync -a --delete $(ROOT)/rtl/cpu/ $(REMOTE):$(RDIR)/rtl/cpu/
	rsync -a --delete --include='/build/tests/' --exclude='/build/*' $(HERE)/ $(REMOTE):$(RDIR)/sim/cpu/
	ssh $(REMOTE) 'make -C $(RDIR)/sim/cpu T="$(T)" LATS="$(LATS)" run' || st=$$?; \
	mkdir -p $(BUILD)/rtl; \
	rsync -a $(REMOTE):$(RDIR)/sim/cpu/build/rtl/ $(BUILD)/rtl/; \
	exit $${st:-0}

# ---------------------------------------------------------------- the model's trace
# The reference model on $(REMOTE), built there from git HEAD
# (model/build_linux.sh), run on the flash images as they are with the
# release's C: and PMM files (model/run_model.sh, MODEL_SECS of wall time),
# with every device access, interrupt and exception in trace.log
# (model/trace_plugin.c; MODEL_TRACE=start=N,count=M traces instructions
# too). It is what a boot of the whole core (make -C sim coreboot with
# --devlog) is compared with: boot/cmp_flow.py, and boot/cmp_dev.py as far
# as the two run in step.
#   make boot-model REMOTE=host
# The bench that ran the boot code on the CPU alone against tb/ngage.h (the
# machine of main.cpp's --machine ngage, a copy of the model's devices as
# they were in October 2026) is gone with the stand-in for the cellular
# software it booted: tb/ngage.h has neither the flash scrambler nor the
# devices the unmodified firmware needs.
BOOT_CS0    ?= $(ROOT)/research/firmware/images/nor/rh29-4.10-cs0.bin
BOOT_CS1    ?= $(ROOT)/research/firmware/images/nor/rh29-4.10-cs1.bin
BOOT        := $(BUILD)/boot
BOOT_C      ?= $(BOOT)/new/boot0.vhd
BOOT_PMM    ?= $(BOOT)/new/boot1.vhd
MDIR        ?= .cache/NGage_MiSTer/model
MODEL_SECS  ?= 120
MODEL_TRACE ?= start=0,count=100000000000,insns=0
$(BOOT)/new/boot0.vhd:
	python3 -I $(ROOT)/tools/mkphone.py $(BOOT)/new
$(BOOT)/new/boot1.vhd: $(BOOT)/new/boot0.vhd
	@test -s $@
boot-model: require-remote $(BOOT_C) $(BOOT_PMM)
	@mkdir -p $(BOOT)/model
	ssh $(REMOTE) 'mkdir -p $(MDIR)/src $(MDIR)/run'
	git -C $(ROOT) archive HEAD model | ssh $(REMOTE) 'rm -rf $(MDIR)/src/model && tar -x -C $(MDIR)/src'
	rsync -a $(HERE)/model/ $(REMOTE):$(MDIR)/tools/
	rsync -a $(BOOT_CS0) $(REMOTE):$(MDIR)/run/cs0.bin
	rsync -a $(BOOT_CS1) $(REMOTE):$(MDIR)/run/cs1.bin
	rsync -a $(BOOT_C) $(REMOTE):$(MDIR)/run/c.vhd
	rsync -a $(BOOT_PMM) $(REMOTE):$(MDIR)/run/pmm.vhd
	ssh $(REMOTE) 'cd $(MDIR) && cp src/model/upp-quirks.txt src/model/cbus-regs.txt run/ && \
		tools/build_linux.sh src/model . $$PWD/deps/root >/dev/null && \
		tools/run_model.sh . run $(MODEL_SECS) $(MODEL_TRACE)'
	rsync -a '$(REMOTE):$(MDIR)/run/*.log' $(BOOT)/model/

clean:
	rm -rf $(BUILD)
