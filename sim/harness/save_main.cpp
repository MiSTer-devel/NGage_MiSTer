// Bench for the CS1 save path (rtl/mister/flash_save.sv with ngage_mem and
// flash_store's marks and MiSTer-side port; sim/harness/save_tb.sv): a
// scripted CPU drives the AMD command set on CS1 through the bus, with the
// SDRAM chip model behind the flash arrays and a model of hps_io's SD slot
// holding the 4 MB C: file or legacy 8 MB save file.
//
//   Vsave_tb [--seed N]
//
//  * a mount of a file that is not 4 or 8 MB is refused (note 2) and loads nothing;
//  * mounting either file copies only C: into the SDRAM in 4 KB
//    requests while the memory system is held, byte for byte, and the CPU
//    reads it through the flash;
//  * writes stay in the SDRAM until an OSD opening or a manual save, then each
//    changed 4 KiB page reaches the file once in first-change order;
//  * writes during the page's reads, during a delayed HPS transfer, and at
//    completion are saved too, even when the page queue overflows;
//  * unsaved changes survive a core reset;
//  * after a detach (an ioctl load of CS1) nothing is written back;
//  * a read-only mount loads but never writes back (note 3).
#include "Vsave_tb.h"
#include "verilated.h"
#include "common.h"
#include "sdram_model.h"
#include "sdram_address.h"

#include <cstring>
#include <map>
#include <set>
#include <vector>

namespace {

constexpr uint32_t CS1_BYTES = 8u << 20;
// in the module (rtl/mem/flash_store.sv)
constexpr uint32_t CS0_AT = 0x2000000u, CS1_AT = 0x3000000u, PMM_AT = 0x3FF0000u;
constexpr int IDLE_CLOCKS = 1000000;
constexpr int PAGE_BLOCKS = 8;

struct Hps {
	std::vector<uint8_t> img;
	enum { IDLE, DELAY, XFER, END } st = IDLE;
	bool wr = false;
	uint32_t lba = 0;
	int blocks = 0, delay = 0, word = 0, gap = 0, phase = 0;
	uint64_t reads = 0, writes = 0;
	std::vector<uint32_t> written;   // starting LBAs, in order
	uint32_t hold_lba = ~0u;         // a write of this block waits hold_clks before its ack
	int hold_clks = 0;
	bool held = false;
	uint32_t finish_lba = ~0u;       // finish this write when the next program starts
	bool manual_on_program = false;  // request a save when the next program starts
	int skew = 0;                    // ... and this many clocks after it
};

struct Bench {
	Vsave_tb *t = new Vsave_tb;
	SdramChip chip;
	Hps hps;
	sim::Rng rng;
	uint64_t cyc = 0;
	uint64_t last_mark = 0, marks = 0;
	bool seen_write = false;         // the awaited program has reached the SDRAM port
	int notes[4] = {0, 0, 0, 0};
	uint64_t first_wr_req = 0;       // the clock of the first write request seen since cleared

	const bool pmm;
	const uint32_t pmm_first;

	explicit Bench(uint32_t seed, bool pmm = false, bool nem4 = false)
		: chip(seed * 5 + 3), rng(seed), pmm(pmm), pmm_first(nem4 ? 0x3F8000u : 0x7F8000u) {
		t->clk = 0; t->nem4 = nem4; t->por = 1; t->reset = 1; t->sdram_init = 1;
		t->wb_cyc = 0; t->wb_stb = 0; t->wb_we = 0; t->wb_adr = 0; t->wb_dat_i = 0; t->wb_sel = 0; t->wb_cti = 7; t->wb_bte = 0;
		t->sdram_dq_i = 0;
		t->img_mounted = 0; t->img_readonly = 0; t->img_size = 0; t->sd_ack = 0; t->sd_buff_addr = 0;
		t->sd_buff_dout = 0; t->sd_buff_wr = 0; t->detach = 0; t->save_now = 0;
		t->eval();
		for (int i = 0; i < 4; i++) tick();
		t->sdram_init = 0; t->por = 0;
		for (int i = 0; i < 4; i++) tick();
		t->reset = 0;
		for (int i = 0; i < 40000 && !t->sdram_ready; i++) tick();
		CHECK(t->sdram_ready, "SDRAM not ready");
	}
	~Bench() { t->final(); delete t; }

	uint16_t mem16(uint32_t at) { return chip.lin(sdram_physical_halfword(at)); }
	uint8_t mem8(uint32_t at) { return (uint8_t)(mem16(at & ~1u) >> (8 * (at & 1))); }

	void hps_step() {
		Hps &h = hps;
		t->save_now = 0;
		t->sd_buff_wr = 0;
		switch (h.st) {
		case Hps::IDLE:
			if (h.manual_on_program && t->chip_write) seen_write = true;
			if (h.manual_on_program && seen_write && h.skew-- <= 0) {
				t->save_now = 1;
				h.manual_on_program = seen_write = false;
			}
			if (t->sd_rd || t->sd_wr) {
				if (t->sd_rd && t->sd_wr) sim::fail("sd_rd and sd_wr together");
				h.wr = t->sd_wr;
				h.lba = t->sd_lba;
				h.blocks = t->sd_blk_cnt + 1;
				if ((uint64_t)(h.lba + h.blocks) * 512 > h.img.size()) sim::fail("HPS asked for blocks %u+%d past the file", h.lba, h.blocks);
				h.delay = rng.chance(10) ? rng.range(300, 1500) : rng.range(20, 150);
				if (h.wr && h.lba == h.hold_lba) { h.delay = h.hold_clks; h.held = true; }
				if (h.wr && !first_wr_req) first_wr_req = cyc;
				CHECK_EQ(h.blocks, PAGE_BLOCKS, "4 KiB HPS request");
				CHECK_EQ(h.lba % PAGE_BLOCKS, 0, "aligned HPS request");
				h.st = Hps::DELAY;
			}
			break;
		case Hps::DELAY:
			if (--h.delay <= 0) {
				t->sd_ack = 1;
				h.word = 0; h.gap = 3; h.phase = 0;
				t->sd_buff_addr = 0;
				h.st = Hps::XFER;
			}
			break;
		case Hps::XFER:
			if (h.gap == 1 && (t->sd_rd || t->sd_wr)) sim::fail("sd_rd/sd_wr still high during the transfer");
			if (--h.gap > 0) break;
			h.gap = rng.range(2, 3);
			if (h.word < 256 * h.blocks) {
				size_t off = (size_t)h.lba * 512 + h.word * 2;
				if (!h.wr) {
					t->sd_buff_addr = h.word;
					t->sd_buff_dout = (uint16_t)(h.img[off] | h.img[off + 1] << 8);
					t->sd_buff_wr = 1;
				} else {
					// hps_io takes the word at the current address, then moves on
					uint16_t w = t->sd_buff_din;
					h.img[off] = (uint8_t)w; h.img[off + 1] = (uint8_t)(w >> 8);
					t->sd_buff_addr = h.word + 1;
				}
				h.word++;
			} else {
				if (h.wr && h.lba == h.finish_lba) {
					// End the SD transfer around the clocks in which the new
					// program is carried out and marked.
					if (t->chip_write) seen_write = true;
					if (!seen_write || h.skew-- > 0) { h.gap = 1; break; }
					h.finish_lba = ~0u;
					seen_write = false;
				}
				t->sd_ack = 0;
				if (h.wr) { h.writes++; h.written.push_back(h.lba); } else h.reads++;
				h.st = Hps::END;
				h.delay = 3;
			}
			break;
		case Hps::END:
			if (--h.delay <= 0) h.st = Hps::IDLE;
			break;
		}
	}

	void tick() {
		t->sdram_dq_i = chip.sample(cyc + 1);
		t->eval();
		if (t->mark && t->rd_ack) sim::fail("a mark and a read's ack in the same clock");
		if (t->mark) { last_mark = cyc; marks++; }
		if (t->note) notes[t->note]++;
		t->clk = 1;
		t->eval();
		cyc++;
		SdramPins sp;
		sp.cs_n = t->sdram_cs_n; sp.ras_n = t->sdram_ras_n; sp.cas_n = t->sdram_cas_n; sp.we_n = t->sdram_we_n;
		sp.ba = t->sdram_ba; sp.a = t->sdram_a; sp.dqm = t->sdram_dqml | t->sdram_dqmh << 1;
		sp.dq_oe = t->sdram_dq_oe != 0; sp.dq_o = t->sdram_dq_o;
		chip.edge(cyc, sp);
		hps_step();
		t->clk = 0;
		t->eval();
	}
	void run(uint64_t n) { while (n--) tick(); }
	void request_save() { t->save_now = 1; tick(); }

	uint32_t access(bool we, uint32_t a, uint32_t d, uint8_t sel) {
		t->wb_cyc = 1; t->wb_stb = 1; t->wb_we = we; t->wb_adr = a & ~3u; t->wb_dat_i = d; t->wb_sel = sel; t->wb_cti = 7;
		uint64_t limit = cyc + 200000;
		uint32_t v = 0;
		for (;;) {
			t->eval();
			bool ack = t->wb_ack || t->wb_err;
			if (ack) v = t->wb_dat_o;
			tick();
			if (ack) break;
			if (cyc > limit) { sim::fail("no answer at %08x", a); break; }
		}
		t->wb_cyc = 0; t->wb_stb = 0;
		tick();
		return v;
	}
	// The chosen flash chip by word address.
	void w16(uint32_t word, uint16_t v) { access(true, (pmm ? 0u : 0x02000000u) + 2 * word, (uint32_t)v * 0x10001u, (word & 1) ? 0xC : 0x3); }
	uint16_t r16(uint32_t word) { return (uint16_t)(access(false, (pmm ? 0u : 0x02000000u) + 2 * word, 0, (word & 1) ? 0xC : 0x3) >> ((word & 1) * 16)); }
	void unlock() { w16(0x555, 0xAA); w16(0x2AA, 0x55); }

	uint16_t chip_word(uint32_t word) {
		if (pmm && t->present && word >= pmm_first) return mem16(PMM_AT + 2 * (word - pmm_first));
		return mem16((pmm ? CS0_AT : CS1_AT) + 2 * word);
	}
	// program a word with the bits of v that are 1 in it now cleared as v
	// says (a program can only clear bits; asking for a 0-to-1 is DQ5's error)
	void program(uint32_t word, uint16_t v) {
		uint16_t want = chip_word(word) & v;
		unlock(); w16(0x555, 0xA0); w16(word, want);
		int polls = 0;
		while (((r16(word) ^ want) & 0x80) && ++polls < 5000) {}
		run(100);
		CHECK_EQ(chip_word(word), want, "programmed word");
	}
	// Hold the last word of this write until the guest changes flash.
	bool program_at_completion(uint32_t lba, uint32_t word, uint16_t value, int skew) {
		hps.finish_lba = lba;
		hps.skew = skew;
		uint64_t end = cyc + 1000000;
		while (!(t->sd_ack && hps.lba == lba && hps.word == 256 * PAGE_BLOCKS) && cyc < end) tick();
		CHECK(cyc < end, "last write waiting for completion");
		program(word, value);
		CHECK_EQ(hps.finish_lba, ~0u, "program released the write");
		return save_pending();
	}
	// Wait for the save in progress. A change marked after its last check
	// must still be pending: another save then takes it. True if so.
	bool save_pending() {
		uint64_t end = cyc + 1000000;
		for (int quiet = 0; quiet < 100 && cyc < end; tick()) quiet = t->active || hps.st != Hps::IDLE ? 0 : quiet + 1;
		const bool pending = t->unsaved;
		if (pending) request_save();
		settle(1000000);
		return pending;
	}
	void erase_sector(uint32_t word) {
		unlock(); w16(0x555, 0x80); unlock(); w16(word, 0x30);
		int polls = 0;
		while (r16(word) != 0xFFFF && ++polls < 100000) {}
		run(100);
	}

	void mount(const std::vector<uint8_t> *img, uint64_t size, bool ro) {
		if (img) hps.img = *img;
		t->img_size = size;
		t->img_readonly = ro;
		t->img_mounted = 1;
		tick();
		t->img_mounted = 0;
		tick();
	}
	// the file equals the chip
	int file_mismatches() {
		int bad = 0;
		uint32_t base = hps.img.size() == CS1_BYTES ? 0x400000 : 0;
		for (uint32_t i = base; i < hps.img.size(); i++)
			if (hps.img[i] != mem8((pmm ? PMM_AT : CS1_AT + 0x400000) + i - base) && bad++ < 3)
				sim::fail("file byte 0x%06x is %02x, the chip has %02x", i, hps.img[i], mem8((pmm ? PMM_AT : CS1_AT + 0x400000) + i - base));
		return bad;
	}
	// until nothing is left to save and no transfer is on
	void settle(uint64_t limit) {
		uint64_t end = cyc + limit;
		while (cyc < end && (t->loading || t->unsaved || t->active || hps.st != Hps::IDLE)) tick();
		run(4);                      // the pulses that end it
		CHECK(!t->loading && !t->unsaved && !t->active, "save window settled");
	}
};

std::vector<uint8_t> pattern(uint32_t seed) {
	std::vector<uint8_t> v(CS1_BYTES);
	uint32_t x = seed;
	for (auto &c : v) { x = x * 1664525u + 1013904223u; c = (uint8_t)(x >> 24); }
	// an erased C: area here and there, as on a fresh image
	for (uint32_t i = 0x7F0000; i < 0x800000; i++) v[i] = 0xFF;
	return v;
}

void check_written(Bench &b, const std::set<uint32_t> &want, const char *what) {
	std::map<uint32_t, int> got;
	for (uint32_t l : b.hps.written) got[l]++;
	for (uint32_t l : want)
		if (got[l] != 1) sim::fail("%s: block 0x%04x written %d times, want once", what, l, got[l]);
	for (auto &kv : got)
		if (!want.count(kv.first)) sim::fail("%s: block 0x%04x written but not changed", what, kv.first);
	printf("  %s: %zu pages written back\n", what, b.hps.written.size());
}

int check_pmm(uint32_t seed, bool nem4) {
	Bench b(seed, true, nem4);
	const uint32_t first = b.pmm_first;
	std::vector<uint8_t> image(65536, 0xF7);
	b.mount(&image, 131072, false);
	b.run(100);
	CHECK_EQ(b.notes[2], 1, "wrong PMM file size rejected");
	CHECK_EQ(b.hps.reads, 0, "wrong PMM file was not read");

	b.mount(&image, image.size(), false);
	CHECK(b.t->loading, "guest held while PMM loads");
	b.settle(500000);
	CHECK_EQ(b.hps.reads, 16, "PMM loads sixteen 4 KiB requests");
	CHECK_EQ(b.file_mismatches(), 0, "loaded PMM bytes");
	CHECK_EQ(b.r16(first), 0xF7F7, "guest reads the first PMM word");

	b.program(first - 1, 0);
	CHECK(!b.t->unsaved, "neighboring firmware word is outside the PMM save");
	if (nem4) {
		b.w16(0x155, 0xAA); b.w16(0x2AA, 0x55); b.w16(0x155, 0x90);
		CHECK_EQ(b.r16(0), 0x0001, "NEM-4 manufacturer");
		CHECK_EQ(b.r16(1), 0x257E, "NEM-4 device ID");
		CHECK_EQ(b.r16(0xE), 0x2502, "NEM-4 extended device ID");
		b.w16(0, 0xF0);
		b.w16(first, 0x40); b.w16(first, 0x1234);
		CHECK_EQ(b.r16(first), 0x0080, "Intel program returns ready status");
		b.w16(first, 0xFF);
		CHECK_EQ(b.r16(first), 0x1234, "Intel program clears bits in the mounted PMM");
		b.w16(first + 0x2000, 0x20);
		b.w16(first + 0x4000, 0xD0);
		CHECK_EQ(b.r16(first + 0x2000), 0xF7F7, "erase confirm must use the selected sector");
		b.w16(first + 0x2000, 0x20); b.w16(first + 0x2000, 0xD0);
		b.w16(first + 0x2000, 0x70);
		unsigned polls = 0;
		while (!(b.r16(first + 0x2000) & 0x80) && ++polls < 100000) {}
		CHECK(polls < 100000, "NEM-4 PMM erase reached ready");
		b.w16(first, 0xFF);
		CHECK_EQ(b.r16(first + 0x2000), 0xFFFF, "NEM-4 PMM erased at the start of a sector");
		CHECK_EQ(b.r16(first + 0x3FFF), 0xFFFF, "NEM-4 PMM erase covers 16 KiB");
		CHECK_EQ(b.r16(first + 0x1FFF), 0xF7F7, "preceding PMM sector survives");
		CHECK_EQ(b.r16(first + 0x4000), 0xF7F7, "following PMM sector survives");
	} else {
		b.program(first, 0x1234);
		b.erase_sector(first + 0x1000);
	}
	b.program(first + 0x7FFF, 0x5678);
	b.t->reset = 1;
	b.run(2000);
	b.t->reset = 0;
	b.request_save();
	b.settle(1000000);
	std::set<uint32_t> dirty = {0, 120};
	for (uint32_t lba = nem4 ? 32 : 16; lba < (nem4 ? 64 : 32); lba += PAGE_BLOCKS) dirty.insert(lba);
	check_written(b, dirty, "PMM program and sector erase");
	CHECK_EQ(b.file_mismatches(), 0, "saved PMM bytes");

	// The PMM queue holds 15 pages. Page 15 goes through the bitmap
	// scan. Change page zero just as that scan finishes.
	b.hps.written.clear();
	for (uint32_t block = 0; block < 128; ++block)
		b.program(first + block * 256 + 1, 0xA000 + block);
	CHECK(b.hps.written.empty(), "all 128 PMM blocks dirty before write-back");
	b.request_save();
	b.program_at_completion(120, first + 2, 0x4321, 12);
	CHECK_EQ(b.hps.written.size(), 17, "revisit page zero after bitmap scan");
	CHECK(!b.hps.written.empty() && b.hps.written.back() == 0, "late PMM block");
	CHECK_EQ(b.file_mismatches(), 0, "file after the last bitmap check");

	Bench reloaded(seed + 1, true, nem4);
	reloaded.mount(&b.hps.img, b.hps.img.size(), true);
	reloaded.settle(500000);
	CHECK_EQ(reloaded.file_mismatches(), 0, "cold PMM reload restores the saved bytes");
	CHECK_EQ(reloaded.r16(first), b.r16(first), "cold PMM reload visible to guest");
	reloaded.program(first, 0x0100);
	reloaded.request_save();
	reloaded.run(IDLE_CLOCKS);
	CHECK_EQ(reloaded.hps.writes, 0, "read-only PMM never writes back");
	CHECK_EQ(b.chip.errors + reloaded.chip.errors, 0, "SDRAM chip model errors");
	if (nem4) {
		// The C: halves each end in four 16 KiB sectors. Exercise the
		// interior group at CS1 + 0x5f0000, where QD has a 64 KiB sector.
		constexpr uint32_t sector = 0x025F4000;
		auto write_c = [&](uint32_t addr, uint16_t value) {
			b.access(true, addr, value * 0x10001u, addr & 2 ? 0xC : 0x3);
		};
		auto read_c = [&](uint32_t addr) {
			return (uint16_t)(b.access(false, addr, 0, addr & 2 ? 0xC : 0x3) >> ((addr & 2) * 8));
		};
		auto unlock_c = [&]() { write_c(0x02000AAA, 0xAA); write_c(0x02000554, 0x55); };
		for (uint32_t addr : {sector - 2, sector, sector + 0x3FFE, sector + 0x4000}) {
			unlock_c(); write_c(0x02000AAA, 0xA0); write_c(addr, 0);
			unsigned polls = 0;
			while (read_c(addr) != 0 && ++polls < 10000) {}
			CHECK(polls < 10000, "NEM-4 C: halfword programs");
		}
		unlock_c(); write_c(0x02000AAA, 0x80); unlock_c(); write_c(sector, 0x30);
		unsigned polls = 0;
		while (read_c(sector) != 0xFFFF && ++polls < 100000) {}
		CHECK(polls < 100000, "NEM-4 C: sector erase completes");
		CHECK_EQ(read_c(sector + 0x3FFE), 0xFFFF, "C: erase covers 16 KiB");
		CHECK_EQ(read_c(sector - 2), 0, "C: erase preserves the preceding sector");
		CHECK_EQ(read_c(sector + 0x4000), 0, "C: erase preserves the following sector");
	}
	return sim::finish("pmm_save");
}

}  // namespace

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	uint32_t seed = 1;
	bool pmm = false, nem4 = false;
	for (int i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "--seed") && i + 1 < argc) seed = (uint32_t)strtoul(argv[++i], nullptr, 0);
		else if (!strcmp(argv[i], "--pmm")) pmm = true;
		else if (!strcmp(argv[i], "--nem4")) nem4 = true;
	}
	if (pmm) return check_pmm(seed, nem4);
	Bench b(seed);

	// a file that is neither 4 nor 8 MB is refused
	printf("mount of an invalid 2 MB file\n");
	std::vector<uint8_t> small(2u << 20, 0);
	b.mount(&small, small.size(), false);
	b.run(5000);
	CHECK_EQ(b.notes[2], 1, "note 2: the save file must be 4 or 8 MB");
	CHECK(!b.t->loading && !b.t->saving_on, "not mounted");
	CHECK_EQ(b.hps.reads, 0, "nothing read");

	// mount: the file into the SDRAM, the memory system held meanwhile
	printf("mount of the 8 MB file\n");
	std::vector<uint8_t> img = pattern(seed * 7 + 1);
	std::vector<uint8_t> firmware(4u << 20);
	for (uint32_t i=0;i<firmware.size();i++) firmware[i]=b.mem8(CS1_AT + i);
	uint64_t t0 = b.cyc;
	b.mount(&img, CS1_BYTES, false);
	CHECK(b.t->loading, "loading after the mount");
	CHECK_EQ(b.notes[1], 1, "note 1: mounted");
	while (b.t->loading && b.cyc < t0 + 60000000) b.tick();
	CHECK(!b.t->loading, "the load finished");
	b.run(20);                   // the last word is on its way into the chip
	printf("  loaded in %llu clocks, %llu requests\n", (unsigned long long)(b.cyc - t0), (unsigned long long)b.hps.reads);
	CHECK_EQ(b.hps.reads, 1024, "4 KB requests");
	int bad = 0;
	for (uint32_t i = 0x400000; i < CS1_BYTES; i++)
		if (b.mem8(CS1_AT + i) != img[i] && bad++ < 3) sim::fail("SDRAM byte 0x%06x is %02x, want %02x", i, b.mem8(CS1_AT + i), img[i]);
	CHECK_EQ(bad, 0, "loaded bytes wrong");
	for (int i = 0; i < 64; i++) {
		uint32_t w = 0x200000 | (b.rng.u32() & 0x1FFFFF);
		CHECK_EQ(b.r16(w), img[2 * w] | img[2 * w + 1] << 8, "CS1 word through the bus");
	}
	CHECK(b.t->saving_on, "saving on");
	for (uint32_t i=0;i<firmware.size();i++) CHECK_EQ(b.mem8(CS1_AT + i),firmware[i],"legacy save must not overwrite firmware");

	// nothing changed: nothing is written back
	printf("idle\n");
	b.request_save();
	b.run(IDLE_CLOCKS);
	CHECK_EQ(b.hps.writes, 0, "no write-back while nothing changed");
	CHECK(!b.t->unsaved, "nothing unsaved");

	// programs and a parameter-sector erase in the C: area
	printf("program and erase\n");
	for (uint32_t w : {0x200123u, 0x2FF000u, 0x3A0010u, 0x3A00FEu, 0x3A07FFu}) b.program(w, 0x1234);
	b.erase_sector(0x3F8000);
	b.run(IDLE_CLOCKS);
	CHECK(b.t->unsaved, "unsaved after the changes");
	CHECK_EQ(b.first_wr_req, 0, "no background writes while the menu is closed");
	CHECK(b.hps.img == img, "the file is unchanged until an OSD opening");
	b.request_save();
	b.settle(4000000);
	check_written(b, {0x2000, 0x2FF0, 0x3A00, 0x3F80, 0x3F88}, "programs and erase");
	CHECK_EQ(b.file_mismatches(), 0, "file bytes wrong after the write-back");

	// Change the page while it is read for the write-back: a word already
	// read, right after the first read's ack and later. Clearing the dirty
	// bit again after the first word would lose this change.
	printf("change during the page's reads\n");
	for (uint32_t after : {0u, 1u, 2u, 3u, 40u, 700u}) {
		const uint32_t page = 0x3100 + 8 * (after % 7), word = page << 8;
		b.hps.written.clear();
		b.program(word, 0x0FFF);
		b.request_save();
		while (!b.t->rd_ack && b.cyc < b.last_mark + 10000) b.tick();
		CHECK(b.t->rd_ack && b.t->rd_addr << 2 == CS1_AT + 2 * word, "first read of the page");
		b.run(after);
		b.program(word, 0);
		CHECK(b.hps.written.empty() && !b.t->sd_wr, "changed during the page's reads");
		b.settle(1000000);
		CHECK(b.hps.written == std::vector<uint32_t>({page, page}), "revisit the page after its reads");
		CHECK_EQ(b.file_mismatches(), 0, "file after a change during the page's reads");
	}

	// a block written again while its write-back is on its way
	printf("change during the write-back\n");
	b.hps.written.clear();
	b.program(0x300200, 0x00FF);
	b.hps.hold_lba = 0x3000;
	b.hps.hold_clks = 60000;
	b.request_save();
	while (!b.hps.held && b.cyc < b.last_mark + IDLE_CLOCKS) b.tick();
	CHECK(b.hps.held, "the write-back reached the file");
	b.program(0x300201, 0x0F0F);             // the same block, while the file waits
	b.hps.hold_lba = ~0u;
	b.settle(4000000);
	{
		int n = 0;
		for (uint32_t l : b.hps.written) n += l == 0x3000;
		CHECK_EQ(n, 2, "the block written again goes out again");
	}
	CHECK_EQ(b.hps.img[2 * 0x300201] | b.hps.img[2 * 0x300201 + 1] << 8, b.chip_word(0x300201), "the later word reached the file");
	CHECK_EQ(b.file_mismatches(), 0, "file bytes wrong after a change during the write-back");

	// A new mark on the last queue check must keep the drive dirty until
	// that block reaches the file, even if the guest makes no more writes.
	printf("change at the end of write-back\n");
	int later = 0;
	for (int skew = 0; skew < 24; skew++) {
		b.hps.written.clear();
		b.program(0x3F0100 + skew, 0x1234);
		b.request_save();
		later += b.program_at_completion(0x3F00, 0x3F0A00 + skew, 0x5678, skew);
		CHECK(b.hps.written == std::vector<uint32_t>({0x3F00, 0x3F08}), "change %d clocks before the end of write-back", skew);
		CHECK_EQ(b.file_mismatches(), 0, "file after the last queue check");
	}
	CHECK(later > 0 && later < 24, "%d of 24 changes came after the last queue check", later);

	// Save C: now
	printf("save now\n");
	b.hps.written.clear();
	b.program(0x380000, 0xAAAA);
	uint64_t ts = b.cyc;
	b.first_wr_req = 0;
	b.request_save();
	b.settle(1000000);
	CHECK(b.first_wr_req && b.first_wr_req < ts + 20000, "save now starts promptly");
	check_written(b, {0x3800}, "save now");
	b.request_save();
	b.run(100);
	CHECK_EQ(b.hps.written.size(), 1, "manual save on a clean drive writes nothing");

	// A second request on the final queue check should not repeat a write.
	b.hps.written.clear();
	b.program(0x380100, 0x5555);
	b.request_save();
	while (b.hps.written.empty() && b.cyc < b.last_mark + IDLE_CLOCKS) b.tick();
	CHECK(!b.hps.written.empty(), "automatic write reached the file");
	b.tick();  // sd_ack fell, the controller advances to the queue check
	b.request_save();
	b.settle(1000000);
	check_written(b, {0x3800}, "save now as write-back ends");

	// A save requested as the first program commits must include it.
	// (One that comes before the change is marked finds nothing to save.)
	int started = 0;
	for (int skew = 0; skew < 24; skew++) {
		b.hps.manual_on_program = true;
		b.hps.skew = skew;
		b.hps.written.clear();
		b.program(0x380200 + skew, 0x4444);
		CHECK(!b.hps.manual_on_program, "save requested as the program commits");
		started += !b.save_pending();
		CHECK_EQ(b.file_mismatches(), 0, "file after a save coincident with the first change");
	}
	CHECK(started > 0 && started < 24, "%d of 24 saves requested as a program commits took it", started);

	// The phone can keep writing for as long as the OSD stays closed.
	printf("stream of changes\n");
	b.hps.written.clear();
	b.first_wr_req = 0;
	for (int i = 0; i < 20; i++) {
		b.program(0x390000 + 0x100 * i, 0x5555);
		b.run(40000);
	}
	CHECK_EQ(b.first_wr_req, 0, "no timed flush during a stream of changes");
	b.request_save();
	b.settle(4000000);
	check_written(b, {0x3900, 0x3908, 0x3910}, "twenty sectors coalesced");
	CHECK_EQ(b.file_mismatches(), 0, "file bytes wrong after the stream");

	// Preserve first-change order across pages, including duplicate marks.
	printf("write-back order\n");
	b.hps.written.clear();
	for (uint32_t w : {0x3C0000u, 0x390000u, 0x3B0000u, 0x390001u, 0x380000u}) b.program(w, 0x00FF);
	b.request_save();
	b.settle(4000000);
	{
		std::vector<uint32_t> want = {0x3C00, 0x3900, 0x3B00, 0x3800};
		CHECK(b.hps.written == want, "write-back order: %zu blocks, first 0x%04x", b.hps.written.size(),
		      b.hps.written.empty() ? 0u : b.hps.written[0]);
	}
	CHECK_EQ(b.file_mismatches(), 0, "file bytes wrong after the ordered write-back");

	// unsaved changes survive a core reset
	printf("core reset\n");
	b.hps.written.clear();
	b.program(0x3B0000, 0x0001);
	b.t->reset = 1; b.run(2000); b.t->reset = 0;
	CHECK(b.t->unsaved && b.hps.written.empty(), "phone reset preserves pending writes");
	b.request_save();
	b.settle(4000000);
	check_written(b, {0x3B00}, "after a core reset");

	// detached by an ioctl load of CS1: nothing more goes to the file
	printf("detach\n");
	b.hps.written.clear();
	b.t->detach = 1; b.tick(); b.t->detach = 0;
	CHECK(!b.t->saving_on, "saving off after a detach");
	b.program(0x3C0000, 0x0002);
	b.request_save();
	b.run(IDLE_CLOCKS);
	CHECK_EQ(b.hps.written.size(), 0, "no write-back after a detach");

	// read-only: loads, never writes back
	printf("read-only mount\n");
	std::vector<uint8_t> img2 = pattern(seed * 13 + 5);
	b.hps.reads = 0;
	b.mount(&img2, CS1_BYTES, true);
	CHECK_EQ(b.notes[3], 1, "note 3: read-only");
	while (b.t->loading && b.cyc < b.last_mark + 60000000) b.tick();
	CHECK_EQ(b.hps.reads, 1024, "the read-only image loads");
	CHECK_EQ(b.mem8(CS1_AT + 0x523456), img2[0x523456], "the read-only image is in the SDRAM");
	b.program(0x3D0000, 0x0003);
	b.request_save();
	b.run(IDLE_CLOCKS);
	CHECK_EQ(b.hps.written.size(), 0, "no write-back from a read-only mount");

	// C:-only file: LBA zero maps to chip offset 0x400000. Firmware writes
	// must never enter the dirty queue, for either save-file layout.
	printf("4 MB C: file and firmware isolation\n");
	std::vector<uint8_t> cdrive(4u << 20, 0xFF);
	b.hps.reads = 0; b.hps.written.clear();
	b.mount(&cdrive, cdrive.size(), false);
	uint64_t load_end = b.cyc + 30000000;
	while (b.t->loading && b.cyc < load_end) b.tick();
	CHECK(!b.t->loading, "4 MB C: load finished");
	b.run(20);
	CHECK_EQ(b.hps.reads, 1024, "4 MB read requests");
	CHECK_EQ(b.file_mismatches(), 0, "4 MB mapping");
	b.program(0x200000, 0x1234); b.program(0x3FFFFF, 0x5678);
	b.program(0x1000, 0); // firmware half: no save mark may reach the file
	b.request_save();
	b.settle(4000000);
	check_written(b, {0, 8184}, "4 MB first/last page offsets");
	CHECK_EQ(b.file_mismatches(), 0, "4 MB saved C:");
	for (uint32_t i=0;i<firmware.size();i++)
		if (i < 0x2000 || i >= 0x2002) CHECK_EQ(b.mem8(CS1_AT + i),firmware[i],"firmware preserved across mounts");

	CHECK_EQ(b.chip.errors, 0, "SDRAM chip model errors");
	printf("save: %llu clocks, %llu marks\n", (unsigned long long)b.cyc, (unsigned long long)b.marks);
	return sim::finish("flash_save");
}
