VERILATOR ?= verilator

# Modules linted as tops of their own, so that a block is checked with its
# default parameters even where the shell ties ports off.
LINT_TOPS := emu lcd_panel video_out keypad_matrix nor_flash mmc_card ngage_input ddram_loader dbg_trace dbg_sti dbg_runtime dbg_counters \
             sdram ddram_flash upp_bus ngage_mem flash_save pmm_date rtc_wall \
             upp_periph upp_intc upp_timers upp_dma upp_mmc upp_lcdif upp_uif upp_cbus upp_gpio upp_dsp_pcm upp_pcm \
             upp_mdi upp_mdi_peer upp_nem4_keypad upp_simif upp_test_sim wb_arb2

.PHONY: help lint test clean cpu-gen cpu-gen-check scramble-check pmm-check

help:
	@echo "make lint   Lint the RTL with Verilator (-Wall)"
	@echo "make test   Build and run every Verilator bench in sim/ (one at a time)"
	@echo "make -C sim <bench>   One bench: lcd video keypad flash mmc bt sdram sdram-faults ddrflash trace runtime upp"
	@echo "                      intc timers periph save pmm-save pmm-date top top-debugger"
	@echo "make clean  Remove sim/build"
	@echo "make cpu-gen        Regenerate rtl/cpu/arm925t_gen.v (tools/gen_cpu.sh, needs sv2v)"
	@echo "make cpu-gen-check  Check that rtl/cpu/arm925t_gen.v matches its sources"
	@echo "make -C sim/cpu     CPU tests (see sim/cpu/Makefile)"
	@echo "make scramble-check Check the flash scrambler's tables (tools/nos_scramble.py, model/hw/ngage_scramble.h)"
	@echo "make pmm-check      Check both release ZIPs against the command-line tools"

# The CPU from its sources (rtl/cpu/arm925t_gen.v, which the shell lints, is
# the sv2v output and is excluded from style checks): the same files
# tools/gen_cpu.sh converts, with the altsyncram simulation model.
CPU_LINT_SRCS := $(wildcard rtl/cpu/arm925t.sv rtl/cpu/arm925t_*.sv)

lint:
	@for t in $(LINT_TOPS); do \
		echo "lint $$t"; \
		$(VERILATOR) --lint-only -Wall --top-module $$t -f lint/rtl.f || exit 1; \
	done
	@echo "lint emu (debug)"
	@$(VERILATOR) --lint-only -Wall -DNGAGE_DEBUG=1 --top-module emu -f lint/rtl.f
	@echo "lint emu (DDR runtime debugger)"
	@$(VERILATOR) --lint-only -Wall -DNGAGE_DDR_DEBUGGER=1 --top-module emu -f lint/rtl.f
	@echo "lint arm925t (sources)"
	@$(VERILATOR) --lint-only -Wall --top-module arm925t -Irtl/cpu lint/exclusions.vlt \
		sim/stubs/altsyncram.sv sim/stubs/altdpram.sv $(CPU_LINT_SRCS)

test:
	$(MAKE) -C sim test

clean:
	$(MAKE) -C sim clean

# The CPU netlist Quartus compiles is generated from rtl/cpu (sv2v); the
# committed copy must match its sources.
cpu-gen:
	tools/gen_cpu.sh

cpu-gen-check:
	@tmp=$$(mktemp); \
	if tools/gen_cpu.sh $$tmp && cmp -s $$tmp rtl/cpu/arm925t_gen.v; then \
		rm -f $$tmp; echo "rtl/cpu/arm925t_gen.v is current"; \
	else \
		rm -f $$tmp; echo "rtl/cpu/arm925t_gen.v is out of date: run make cpu-gen"; exit 1; \
	fi

# The flash scrambler: the Python reference against its own formulas, and the
# tables in the model's header against the ones the reference generates.
scramble-check:
	python3 -I tools/nos_scramble.py --selftest
	python3 -I tools/nos_scramble.py --check-c model/hw/ngage_scramble.h

pmm-check:
	python3 -B web/test_drives.py
