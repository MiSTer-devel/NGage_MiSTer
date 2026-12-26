// SPDX-License-Identifier: GPL-2.0-or-later
// Bench for rtl/mem/flash_store.sv: the three flash chips' memory ports and
// the four MiSTer-side ones on a model of the SDRAM controller's second port.
//
//   Vflash_store [--seed N] [--clocks N]
//
//  * every access reaches the module once, at the address the map in the
//    module's header gives (QD and NEM-4, with and without the PMM overlay),
//    with its data in its own byte lanes, and is held until it is answered;
//  * an answer goes to the client that asked, once, while its request is up,
//    with what the module holds;
//  * the chips and the MiSTer side take turns when both wait;
//  * a reset drops the chips' requests without an answer, now or later, and
//    the MiSTer side works on through it;
//  * a write by a chip to CS1 or to the overlay marks its 512-byte block,
//    every other access marks nothing, and a mark never comes with an answer
//    to the MiSTer side;
//  * c_blank follows C:'s contents since its first word was last loaded.
#include "Vflash_store.h"
#include "verilated.h"
#include "common.h"

#include <cstring>
#include <vector>

namespace {

constexpr int HOSTS = 4;

struct Client {
	bool req = false, we = false;
	uint32_t at = 0;        // the byte address in the module, by this bench's map
	uint32_t data = 0;
	uint8_t be = 0;
	int half = 0, gap = 0;
	bool started = false;
	uint64_t since = 0, done = 0, worst = 0;
};

struct Bench {
	Vflash_store *t = new Vflash_store;
	sim::Rng rng;
	std::vector<uint32_t> mem = std::vector<uint32_t>(16u << 20);
	Client chip[3], host[HOSTS];
	uint64_t cyc = 0;
	bool traffic = true, chips_on = true, hosts_on = true, hot = false;
	// the port
	bool busy = false, w_we = false;
	uint32_t w_addr = 0, w_data = 0;
	uint8_t w_be = 0;
	int left = 0, owner = -1;        // 0-2 a chip, 3.. a host
	bool dropped = false;            // the chip's request went away with a reset
	int want_mark = -1, want_pmm = -1;
	bool blank = true;
	uint64_t marks = 0, pmm_marks = 0, drops = 0, turns = 0;

	explicit Bench(uint32_t seed) : rng(seed) {
		for (auto &w : mem) w = rng.u32();
		t->clk = 0; t->reset = 1; t->nem4 = 0; t->pmm_overlay = 0;
		t->chip_req = 0; t->host_req = 0; t->sdr_ack = 0; t->sdr_rdata = 0;
		t->eval();
	}
	~Bench() { t->final(); delete t; }

	uint32_t map(int cs, uint32_t word) const {
		if (cs == 1) return 0x3000000u + 2 * word;
		if (cs == 2) return 0x2800000u + 2 * word;
		if (t->pmm_overlay && word >= 0x7F8000u) return 0x3FF0000u + 2 * (word - 0x7F8000u);
		return 0x2000000u + 2 * (t->nem4 ? word & 0x3FFFFFu : word);
	}

	void new_chip(int cs) {
		Client &c = chip[cs];
		uint32_t word = rng.u32() & (cs ? 0x3FFFFFu : 0x7FFFFFu);
		if (hot || rng.chance(50)) word = (cs == 1 ? 0x200000u : cs == 2 ? 0u : 0x7F7FF0u) + (rng.u32() & 0x3F);   // C:'s start, the PMM's edge
		if (cs == 0 && t->nem4) word |= 0x400000u;       // as ngage_mem drives it
		uint16_t v = rng.chance(50) ? 0xFFFF : (uint16_t)rng.u32();
		c.req = true; c.started = false; c.we = rng.chance(50); c.since = cyc;
		uint32_t at = map(cs, word);
		c.half = at >> 1 & 1;
		c.at = at & ~3u;
		c.data = v * 0x10001u;
		c.be = c.half ? 0xC : 0x3;
		if (cs == 0) t->cs0_addr = word; else if (cs == 1) t->cs1_addr = word; else t->cs2_addr = word;
		t->chip_we = (t->chip_we & ~(1 << cs)) | c.we << cs;
		uint64_t w = t->chip_wdata;
		t->chip_wdata = (w & ~(0xFFFFull << (16 * cs))) | (uint64_t)v << (16 * cs);
	}
	void new_host(int n) {
		Client &c = host[n];
		c.req = true; c.started = false; c.we = rng.chance(60); c.since = cyc;
		c.at = 0x2000000u | (rng.u32() & 0x1FFFFFCu);
		if (hot || rng.chance(50)) c.at = 0x3400000u + (rng.u32() & 0x3C);
		c.data = rng.chance(50) ? 0xFFFFFFFFu : rng.u32();
		c.be = rng.chance(50) ? 0xF : rng.chance(50) ? 0x3 : 0xC;
		// (other data in the lanes it does not write tells it from a chip's write)
		if (c.be != 0xF) c.data ^= c.be == 0x3 ? 0x5AA50000u : 0x00005AA5u;
		t->host_we = (t->host_we & ~(1 << n)) | c.we << n;
		t->host_be = (t->host_be & ~(0xF << (4 * n))) | c.be << (4 * n);
		t->host_wdata[n] = c.data;
		set_host_addr(n, c.at >> 2);
	}
	void set_host_addr(int n, uint32_t v) {
		for (int i = 0; i < 24; i++) {
			int b = 24 * n + i;
			uint32_t &w = t->host_addr[b / 32];
			w = (w & ~(1u << (b % 32))) | (v >> i & 1) << (b % 32);
		}
	}

	void tick() {
		// the port's answer in this clock
		t->sdr_ack = 0;
		t->sdr_rdata = rng.u32();
		if (busy && --left <= 0) {
			t->sdr_ack = 1;
			if (w_we) {
				for (int i = 0; i < 4; i++) if (w_be >> i & 1) {
					mem[w_addr >> 2] = (mem[w_addr >> 2] & ~(0xFFu << (8 * i))) | (w_data & (0xFFu << (8 * i)));
					if (w_addr >> 22 == 0xD && (w_data >> (8 * i) & 0xFF) != 0xFF) next_dirty = true;
				}
				if (owner >= 3 && w_addr == 0x3400000u && (w_be & 1)) next_blank = true;
				if (owner < 3) {
					if (w_addr >> 23 == 6) want_mark = w_addr >> 9 & 0x3FFF;
					if (w_addr >> 16 == 0x3FF) want_pmm = w_addr >> 9 & 0x7F;
				}
			} else t->sdr_rdata = mem[w_addr >> 2];
		}
		t->eval();

		// a waiting access stays as it is
		if (busy) CHECK(t->sdr_req && t->sdr_addr << 2 == w_addr && (bool)t->sdr_we == w_we && (!w_we || (t->sdr_wdata == w_data && t->sdr_be == w_be)),
			"an access changed while it waited (cycle %llu)", (unsigned long long)cyc);
		// answers
		const int ha = t->host_ack, ca = t->chip_ack;
		CHECK(__builtin_popcount(ha | ca << HOSTS) <= 1, "two answers in one clock");
		CHECK(!((t->mark || t->pmm_mark) && ha), "a mark and an answer to the MiSTer side in one clock");
		for (int i = 0; i < 3; i++) if (ca >> i & 1) answer(chip[i], i, t->chip_rdata, chip[i].half ? 16 : 0, 0xFFFF);
		for (int i = 0; i < HOSTS; i++) if (ha >> i & 1) answer(host[i], 3 + i, t->host_rdata, 0, 0xFFFFFFFFu);
		// marks, in the clock after the write was carried out
		if (cyc) {       // (at power-up the FPGA's registers are 0, the model's random)
			CHECK_EQ((bool)t->mark, mark_due >= 0, "mark");
			CHECK_EQ((bool)t->pmm_mark, pmm_due >= 0, "PMM mark");
		}
		if (t->mark && mark_due >= 0) { CHECK_EQ(t->mark_blk, mark_due, "marked block"); marks++; }
		if (t->pmm_mark && pmm_due >= 0) { CHECK_EQ(t->pmm_mark_blk, pmm_due, "marked PMM block"); pmm_marks++; }
		CHECK_EQ((bool)t->c_blank, blank, "c_blank");

		// a new access: it must be one that is asked for
		if (t->sdr_req && !busy) {
			busy = true;
			left = rng.chance(70) ? rng.range(1, 12) : rng.range(12, 60);
			w_addr = t->sdr_addr << 2; w_we = t->sdr_we; w_data = t->sdr_wdata; w_be = t->sdr_be;
			owner = -1; dropped = false;
			for (int i = 0; i < 3 + HOSTS && owner < 0; i++) {
				Client &c = i < 3 ? chip[i] : host[i - 3];
				if (c.req && !c.started && c.at == w_addr && c.we == w_we && (!w_we || (c.data == w_data && c.be == w_be))) { owner = i; c.started = true; }
			}
			CHECK(owner >= 0, "an access nobody asked for: %s 0x%07x be %x (cycle %llu)", w_we ? "write" : "read", w_addr, w_be, (unsigned long long)cyc);
		}
		const bool acked = t->sdr_ack;
		t->clk = 1; t->eval();
		mark_due = want_mark; pmm_due = want_pmm; want_mark = want_pmm = -1;
		if (next_blank) blank = true;
		if (next_dirty) blank = false;
		next_blank = next_dirty = false;
		if (acked) busy = false;

		// the clients' registers
		for (int i = 0; i < 3; i++) step(chip[i], ca >> i & 1, i, true);
		for (int i = 0; i < HOSTS; i++) step(host[i], ha >> i & 1, i, false);
		t->chip_req = chip[0].req | chip[1].req << 1 | chip[2].req << 2;
		int hr = 0;
		for (int i = 0; i < HOSTS; i++) hr |= host[i].req << i;
		t->host_req = hr;
		t->clk = 0; t->eval();
		cyc++;
	}
	int mark_due = -1, pmm_due = -1;
	bool next_blank = false, next_dirty = false;
	int last_class = -1;

	void answer(Client &c, int who, uint32_t got, int shift, uint32_t mask) {
		// (of two equal requests the first was taken for the one carried out)
		if (c.req && !c.started) for (int i = 0; i < 3 + HOSTS; i++) {
			Client &d = i < 3 ? chip[i] : host[i - 3];
			if (d.req && d.started && d.at == c.at && d.we == c.we && (!c.we || (d.data == c.data && d.be == c.be))) { d.started = false; c.started = true; break; }
		}
		if (!c.req || !c.started) { sim::fail("client %d answered without an access of its own (cycle %llu)", who, (unsigned long long)cyc); return; }
		if (!c.we) CHECK_EQ(got & mask, mem[c.at >> 2] >> shift & mask, "read data");
		c.done++;
		c.worst = std::max(c.worst, cyc - c.since);
		// both classes waiting throughout: they take turns
		const int cls = who >= 3;
		if (hot) { if (last_class == cls) turns++; last_class = cls; }
	}
	void step(Client &c, bool ack, int n, bool is_chip) {
		if (ack) { c.req = false; c.gap = hot || rng.chance(50) ? 0 : rng.range(1, 40); }
		if (is_chip && t->reset) { if (c.req) { c.req = false; drops++; } return; }
		if (c.req || !traffic || !(is_chip ? chips_on : hosts_on)) return;
		if (c.gap > 0) { c.gap--; return; }
		if (is_chip) new_chip(n); else new_host(n);
	}
	void run(uint64_t n) { while (n--) tick(); }
	void drain() {
		traffic = false;
		uint64_t end = cyc + 20000;
		auto waiting = [&]() { bool w = busy; for (auto &c : chip) w |= c.req; for (auto &c : host) w |= c.req; return w; };
		while (waiting() && cyc < end) tick();
		CHECK(!waiting(), "requests left without an answer");
		run(8);
		traffic = true;
	}
};

}  // namespace

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	uint32_t seed = 1;
	uint64_t clocks = 1000000;
	for (int i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "--seed") && i + 1 < argc) seed = (uint32_t)strtoul(argv[++i], nullptr, 0);
		else if (!strcmp(argv[i], "--clocks") && i + 1 < argc) clocks = strtoull(argv[++i], nullptr, 0);
	}
	Bench b(seed);
	// the MiSTer side alone while the chips are held, as when images load
	b.run(20000);
	uint64_t loaded = 0;
	for (auto &c : b.host) loaded += c.done;
	CHECK(loaded > 500, "the MiSTer side works through a reset");
	for (int mode = 0; mode < 4; mode++) {
		b.drain();
		b.t->reset = 1; b.run(3);
		b.t->nem4 = mode & 1; b.t->pmm_overlay = mode >> 1;
		b.run(3);
		b.t->reset = 0;
		// resets at every distance from a request
		for (int i = 0; i < 400; i++) {
			b.run(b.rng.range(5, 200));
			b.t->reset = 1; b.run(b.rng.range(1, 30)); b.t->reset = 0;
		}
		b.run(clocks / 4);
		// every client waiting all the time
		b.hot = true; b.last_class = -1; b.turns = 0;
		b.run(20000);
		CHECK_EQ(b.turns, 0u, "two answers in a row to one side while the other waited");
		b.hot = false;
	}
	b.drain();
	uint64_t worst = 0;
	for (auto &c : b.chip) { CHECK(c.done > 200, "a chip's accesses"); worst = std::max(worst, c.worst); }
	for (auto &c : b.host) CHECK(c.done > 100, "a MiSTer-side client's accesses");
	CHECK(b.marks > 1000 && b.pmm_marks > 100 && b.drops > 100, "too little traffic of some kind");
	printf("%llu clocks: chips %llu/%llu/%llu, MiSTer side %llu/%llu/%llu/%llu, %llu marks, %llu PMM marks, %llu requests dropped by a reset, a chip waited %llu clocks at most\n",
		(unsigned long long)b.cyc, (unsigned long long)b.chip[0].done, (unsigned long long)b.chip[1].done, (unsigned long long)b.chip[2].done,
		(unsigned long long)b.host[0].done, (unsigned long long)b.host[1].done, (unsigned long long)b.host[2].done, (unsigned long long)b.host[3].done,
		(unsigned long long)b.marks, (unsigned long long)b.pmm_marks, (unsigned long long)b.drops, (unsigned long long)worst);
	return sim::finish("flash_store");
}
