// SPDX-License-Identifier: GPL-2.0-or-later
// Bench for rtl/mister/flash_loader.sv: images sent a halfword at a time as
// hps_io does, into a model of the SDRAM's flash part.
//
//   Vflash_loader [--seed N]
//
//  * every halfword reaches its place in the module once: CS0 at 0x2000000,
//    CS1 at 0x3000000, NEM-4's CS2 (the second half of its F4 file) at
//    0x2800000, C: left alone while preserve_c is high;
//  * the scrambled area CS0 names at 0x174 / 0x178 is written decoded by the
//    formulas of model/hw/ngage_scramble.h, from its first halfword to its
//    last, and everything around it as it came; headers that are not whole
//    pages, are out of order, beyond the chip or erased give no area; the
//    area is the present file's, not the one loaded before;
//  * the file lengths choose the profile; a wrong length, or a pair that
//    does not agree, is reported and not taken; a file that overwrites the
//    8 MB that CS2 and the QD's CS0 share takes the other file's flag.
#include "Vflash_loader.h"
#include "verilated.h"
#include "common.h"
#include "../../model/hw/ngage_scramble.h"

#include <cstring>
#include <vector>

namespace {

constexpr uint32_t MB = 1u << 20;

struct Bench {
	Vflash_loader *t = new Vflash_loader;
	sim::Rng rng;
	std::vector<uint8_t> mem = std::vector<uint8_t>(32 * MB, 0xA5);    // from 0x2000000
	uint64_t cyc = 0, writes = 0, errors = 0;
	int left = 0;
	bool waiting = false;
	uint32_t w_addr = 0, w_data = 0;
	uint8_t w_be = 0;

	explicit Bench(uint32_t seed) : rng(seed) {
		t->clk = 0; t->reset = 1; t->ioctl_download = 0; t->ioctl_index = 0; t->ioctl_wr = 0; t->ioctl_addr = 0;
		t->ioctl_dout = 0; t->preserve_c = 0; t->mem_ack = 0;
		for (int i = 0; i < 4; i++) tick();
		t->reset = 0;
		tick();
	}
	~Bench() { t->final(); delete t; }

	void tick() {
		t->mem_ack = 0;
		t->eval();
		if (waiting) CHECK(t->mem_req && t->mem_addr == w_addr && t->mem_wdata == w_data && t->mem_be == w_be, "a waiting write changed");
		if (t->mem_req) {
			if (!waiting) { waiting = true; left = rng.range(1, 12); w_addr = t->mem_addr; w_data = t->mem_wdata; w_be = t->mem_be; }
			if (--left <= 0) {
				waiting = false;
				t->mem_ack = 1;
				CHECK(w_addr >= 0x2000000u / 4, "a write outside the flash part");
				for (int i = 0; i < 4; i++) if (w_be >> i & 1) mem.at(4ull * w_addr - 0x2000000u + i) = (uint8_t)(w_data >> (8 * i));
				writes++;
			}
		}
		if (t->size_error) errors++;
		t->clk = 1; t->eval();
		t->clk = 0; t->eval();
		cyc++;
	}
	void begin(int index) { t->ioctl_index = index; t->ioctl_download = 1; for (int i = 0; i < 4; i++) tick(); }
	void word(uint32_t at, uint16_t v) {
		for (int i = 0; t->ioctl_wait && i < 1000; i++) tick();
		CHECK(!t->ioctl_wait, "the loader never takes another word");
		t->ioctl_addr = at; t->ioctl_dout = v; t->ioctl_wr = 1;
		tick();
		t->ioctl_wr = 0;
		t->ioctl_dout = (uint16_t)rng.u32();
		tick();
	}
	void end() {
		while (t->ioctl_wait) tick();
		for (int i = 0; i < 4; i++) tick();
		t->ioctl_download = 0;
		for (int i = 0; i < 4; i++) tick();
	}
	// parts of a file, always with its last word
	void send(int index, const std::vector<uint8_t> &f, const std::vector<std::pair<uint32_t, uint32_t>> &parts) {
		begin(index);
		for (auto [a, e] : parts) for (; a < e; a += 2) word(a, (uint16_t)(f[a] | f[a + 1] << 8));
		uint32_t z = (uint32_t)f.size() - 2;
		word(z, (uint16_t)(f[z] | f[z + 1] << 8));
		end();
	}
};

void put32(std::vector<uint8_t> &v, uint32_t at, uint32_t x) { for (int i = 0; i < 4; i++) v[at + i] = (uint8_t)(x >> (8 * i)); }

}  // namespace

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	uint32_t seed = 1;
	for (int i = 1; i < argc; i++)
		if (!strcmp(argv[i], "--seed") && i + 1 < argc) seed = (uint32_t)strtoul(argv[++i], nullptr, 0);
	Bench b(seed);
	auto image = [&](uint32_t bytes) { std::vector<uint8_t> v(bytes); for (auto &c : v) c = (uint8_t)b.rng.u32(); return v; };

	// the scrambled area
	struct Case { uint32_t first, end, size; bool valid; const char *what; };
	const Case cases[] = {
		{0xA000, 0x2AD000, 16 * MB, true, "RH-29's area"},
		{0x1000, 0x2000, 16 * MB, true, "one page"},
		{0x7FF000, 0x801000, 16 * MB, true, "across the middle of the chip"},
		{0xFFF000, 16 * MB, 16 * MB, true, "up to the chip's end"},
		{0x3000, 0x5000, 8 * MB, true, "in an 8 MB image"},
		{0xFFFFFFFF, 0xFFFFFFFF, 16 * MB, false, "an erased header"},
		{0xA002, 0x2AD000, 16 * MB, false, "a first word inside a page"},
		{0xA000, 0x2AD800, 16 * MB, false, "an end inside a page"},
		{0x5000, 0x5000, 16 * MB, false, "an empty area"},
		{0x6000, 0x5000, 16 * MB, false, "an area out of order"},
		{0xA000, 16 * MB + 0x1000, 16 * MB, false, "an end past the chip"},
		{0x0100A000, 0x0102D000, 16 * MB, false, "an area past the chip"},
	};
	uint64_t decoded = 0;
	for (const Case &c : cases) {
		std::vector<uint8_t> f = image(c.size);
		put32(f, 0x174, c.first); put32(f, 0x178, c.end);
		std::vector<uint8_t> want = f;
		if (c.valid) ngage_descramble_buf(&want[c.first], c.first, c.end - c.first);
		// around both ends, a stretch inside, and random pages of the area
		std::vector<std::pair<uint32_t, uint32_t>> parts = {{0, 0x1400}};
		auto part = [&](uint32_t mid, uint32_t n) {
			uint32_t lo = std::max(mid > n ? mid - n : 0u, parts.back().second), hi = std::min(mid + n, c.size);
			if (lo < hi) parts.push_back({lo, hi});
		};
		const uint32_t first = c.first & 0xFFFFFE, end = std::min(c.end, c.size);
		if (c.first < c.size) {
			part(first, 0x800);
			if (c.valid && end - first > 0x10000)
				for (uint32_t at = first + 0x1000, step = ((end - first) / 24) & ~0xFFFu; at + 0x1000 < end; at += step) part(at + (b.rng.u32() & 0xFFE), 0x100);
			part(end, 0x800);
		}
		b.errors = 0;
		b.send(b.rng.chance(50) ? 3 : 0x103, f, parts);
		CHECK_EQ(b.errors, 0, c.what);
		int bad = 0;
		for (auto [a, e] : parts) for (; a < e; a += 2) {
			if (memcmp(&b.mem[a], &want[a], 2) && bad++ < 3)
				sim::fail("%s: 0x%06x holds %02x%02x, want %02x%02x", c.what, a, b.mem[a + 1], b.mem[a], want[a + 1], want[a]);
			if (c.valid && a >= c.first && a < c.end) decoded++;
		}
		CHECK_EQ(b.t->nem4, c.size == 8 * MB, "profile");
	}
	CHECK(decoded > 15000, "decoded halfwords checked");
	printf("scrambled area: %llu halfwords decoded, headers and edges passed\n", (unsigned long long)decoded);

	// every bit of the address and of the word in the decoder: the whole of a
	// 4 MB area is too long here, so single halfwords all over it
	{
		std::vector<uint8_t> f = image(16 * MB);
		put32(f, 0x174, 0x1000); put32(f, 0x178, 16 * MB);
		b.begin(3);
		for (uint32_t a = 0x170; a < 0x180; a += 2) b.word(a, (uint16_t)(f[a] | f[a + 1] << 8));
		for (int i = 0; i < 60000; i++) {
			uint32_t a = 0x1000 + b.rng.u32() % (16 * MB - 0x1000) & ~1u;
			uint16_t v = i < 16 ? (uint16_t)(1u << i) : (uint16_t)b.rng.u32();
			b.word(a, v);
			while (b.t->ioctl_wait) b.tick();
			CHECK_EQ(b.mem[a] | b.mem[a + 1] << 8, ngage_descramble(v, a), "a decoded halfword");
		}
		b.end();
	}

	// places and flags; the present CS0 is a QD's
	std::vector<uint8_t> cs0 = image(16 * MB), cs1 = image(8 * MB), pair = image(16 * MB), small = image(8 * MB);
	for (auto *f : {&cs0, &small}) put32(*f, 0x174, 0xFFFFFFFF);
	auto at = [&](uint32_t module) { return &b.mem[module - 0x2000000u]; };
	std::fill(b.mem.begin(), b.mem.end(), 0xA5);
	b.errors = 0;
	b.send(3, cs0, {{0, 64}, {8 * MB - 64, 8 * MB + 64}});
	CHECK_EQ(b.t->loaded, 1, "CS0 loaded");
	b.send(4, cs1, {{0, 64}, {4 * MB - 64, 4 * MB + 64}});
	CHECK(b.t->loaded == 3 && b.t->profile_match && !b.t->nem4 && !b.errors, "a QD pair");
	CHECK(!memcmp(at(0x2000000), &cs0[0], 64) && !memcmp(at(0x27FFFC0), &cs0[8 * MB - 64], 128) && !memcmp(at(0x2FFFFFE), &cs0[16 * MB - 2], 2), "CS0's place");
	CHECK(!memcmp(at(0x3000000), &cs1[0], 64) && !memcmp(at(0x33FFFC0), &cs1[4 * MB - 64], 128) && !memcmp(at(0x37FFFFE), &cs1[8 * MB - 2], 2), "CS1's place");
	uint64_t touched = 0;
	for (uint8_t v : b.mem) touched += v != 0xA5;
	CHECK(touched <= 64 + 128 + 2 + 64 + 128 + 2, "writes outside the images' places");

	// a mounted C: is kept
	b.t->preserve_c = 1;
	memset(at(0x3400000), 0x11, 4 * MB);
	b.send(4, pair, {{4 * MB - 64, 4 * MB + 64}, {8 * MB - 64, 8 * MB + 64}});
	CHECK(!memcmp(at(0x33FFFC0), &pair[4 * MB - 64], 64) && !memcmp(at(0x2800000), &pair[8 * MB], 64) && !memcmp(at(0x2FFFFFE), &pair[16 * MB - 2], 2), "NEM-4's CS1 and CS2");
	bool kept = true;
	for (uint32_t i = 0; i < 4 * MB; i++) kept &= *at(0x3400000 + i) == 0x11;
	CHECK(kept, "C: is left alone while a save is mounted");
	b.t->preserve_c = 0;
	// CS2 has overwritten the QD's CS0: that has to come again
	CHECK(b.t->loaded == 2 && b.errors == 1 && !b.t->profile_match, "a NEM-4 F4 after a QD F3");
	b.send(3, small, {{0, 64}});
	CHECK(b.t->loaded == 3 && b.t->profile_match && b.t->nem4 && b.errors == 1, "a NEM-4 pair");
	b.send(4, pair, {{0, 64}});
	CHECK(b.t->loaded == 3 && b.t->nem4 && b.errors == 1, "NEM-4's F4 again");
	b.send(3, cs0, {{0, 64}});
	CHECK(b.t->loaded == 1 && !b.t->nem4 && b.errors == 2, "a QD F3 over NEM-4's CS2");
	b.send(4, cs1, {{0, 64}});
	CHECK(b.t->loaded == 3 && b.t->profile_match && b.errors == 2, "the QD pair again");

	// lengths
	b.send(3, image(4 * MB), {});
	CHECK(b.t->loaded == 2 && b.errors == 3, "a 4 MB F3");
	b.begin(3); for (uint32_t a : {0u, 16 * MB - 2, 16 * MB}) b.word(a, 0); b.end();
	CHECK(b.t->loaded == 2 && b.errors == 4, "an F3 past 16 MB");
	printf("places, C:, profiles and lengths passed (%llu clocks)\n", (unsigned long long)b.cyc);
	return sim::finish("flash_loader");
}
