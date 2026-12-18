// SPDX-License-Identifier: GPL-2.0-or-later
// Drive the recorder, then decode its actual DDR image in runtime_test.py.
#include "Vdbg_runtime.h"
#include "verilated.h"
#include <cassert>
#include <cstdint>
#include <fstream>

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	Vdbg_runtime d;
	constexpr unsigned base = 0x331F0000u / 8;
	uint64_t mem[8192] = {(uint64_t(41) << 32) | 0x3354474E};
	unsigned clocks = 0, response = 0, reads = 0;
	bool block = false;
	auto tick = [&]() {
		d.ld_busy = block || clocks % 5 < 2;
		d.ld_valid = response && clocks == response;
		d.ld_data = mem[0];
		d.clk = 0;
		d.eval();
		bool held = (d.ld_rd || d.ld_we) && d.ld_busy && !d.reset;
		auto addr = d.ld_addr;
		auto data = d.ld_din;
		auto we = d.ld_we;
		if (!d.reset && (we || d.ld_rd) && !d.ld_busy) {
			assert(we != d.ld_rd && addr >= base && addr < base + 8192);
			if (we) mem[addr - base] = data;
			else {
				assert(addr == base);
				reads++;
				response = clocks + 7;
			}
		}
		d.clk = 1;
		d.eval();
		if (held) {
			assert(d.ld_addr == addr && d.ld_we == we && d.ld_rd == !we);
			if (we) assert(d.ld_din == data);
		}
		clocks++;
	};
	auto run = [&](unsigned n) { while (n--) tick(); };
	auto dump = [&](const char *name) {
		std::ofstream out(name, std::ios::binary);
		out.write(reinterpret_cast<char *>(mem), sizeof mem);
		assert(out.good());
	};
	d.reset = d.cpu_reset = 1;
	d.sti_we = d.retire = d.fault = d.bus_req = d.bus_err = 0;
	d.fetch_pc = 0x1000;
	d.cpsr = 0x13;
	d.keys = d.status = d.irq_src = d.irq_mask = d.fiq_mask = 0;
	run(4);
	d.reset = d.cpu_reset = 0;
	d.sti_we = 1;
	d.sti_data = 0x42417879;
	d.sti_be = 10;
	tick();
	d.sti_we = 0;
	d.bus_req = d.bus_we = d.bus_ack = d.retire = 1;
	d.bus_sel = 15;
	for (unsigned i = 0; i < 24; ++i) {
		d.wb_pc = 0x2008 + 4*i;
		d.fault = i == 3 ? 2 : 0;
		d.bus_addr = i < 3 ? 0x0C0047F0 + 4*i : 4*i;
		d.bus_wdata = i + 10;
		tick();
	}
	d.bus_req = d.retire = 0;
	d.cpu_reset = 1;
	run(4);
	d.cpu_reset = 0;
	d.sti_we = 1;
	d.sti_data = 0x0A434241;
	d.sti_be = 15;
	tick();
	d.sti_we = 0;
	run(2800);
	assert(reads == 1 && d.count == 6);
	dump("sample.bin");

	// Saturate the FIFO under backpressure. Follow with enough spaced
	// writes to wrap the DDR ring without any additional producer drops.
	block = true;
	d.sti_we = 1;
	run(300);
	d.sti_we = 0;
	block = false;
	run(12000);
	assert(d.dropped > 0);
	for (int i = 0; i < 1100; ++i) {
		d.sti_we = 1;
		d.sti_data = i;
		tick();
		d.sti_we = 0;
		run(39);
	}
	run(3000);
	dump("wrap.bin");
	d.reset = 1;
	run(4);
	d.reset = 0;
	run(100);
	assert(reads == 2);
	dump("reload.bin");
}
