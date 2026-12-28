# Modules linted as tops of their own, so that a block is checked with its
# default parameters even where the shell ties ports off.
LINT_TOPS := emu arm925t lcd_panel video_out keypad_matrix nor_flash mmc_card bt_module ngage_input ddram_loader dbg_trace dbg_runtime dbg_counters \
             sdram ddram_flash upp_bus ngage_mem flash_save pmm_date rtc_wall \
             upp_periph upp_intc upp_timers upp_dma upp_mmc upp_lcdif upp_uif upp_cbus upp_gpio upp_dsp_pcm upp_pcm upp_tone \
             upp_mdi upp_mdi_peer upp_nem4_keypad upp_simif upp_test_sim wb_arb2

.PHONY: help lint test clean scramble-check pmm-check

help:
	@echo "make lint   Lint the RTL with Verilator in Docker (-Wall)"
	@echo "make test   Build and run every Verilator bench in sim/ (one at a time)"
	@echo "make -C sim <bench>   One bench: lcd video keypad flash mmc bt bt-serial bt-setup sdram sdram-faults ddrflash trace runtime upp"
	@echo "                      intc timers periph save pmm-save pmm-date top top-debugger"
	@echo "make clean  Remove sim/build/docker"
	@echo "make -C sim/cpu     CPU tests (see sim/cpu/Makefile)"
	@echo "make scramble-check Check the flash scrambler's tables (tools/nos_scramble.py, model/hw/ngage_scramble.h)"
	@echo "make pmm-check      Check both release ZIPs against the command-line tools"

lint:
	@for t in $(LINT_TOPS); do \
		echo "lint $$t"; \
		sim/verilator.sh verilator --lint-only -Wall --top-module $$t -f lint/rtl.f || exit 1; \
	done
	@echo "lint emu (debug)"
	@sim/verilator.sh verilator --lint-only -Wall -DNGAGE_DEBUG=1 --top-module emu -f lint/rtl.f

test:
	$(MAKE) -C sim test

clean:
	$(MAKE) -C sim clean

# The flash scrambler: the Python reference against its own formulas, and the
# tables in the model's header against the ones the reference generates.
scramble-check:
	python3 -I tools/nos_scramble.py --selftest
	python3 -I tools/nos_scramble.py --check-c model/hw/ngage_scramble.h

pmm-check:
	python3 -B web/test_drives.py
