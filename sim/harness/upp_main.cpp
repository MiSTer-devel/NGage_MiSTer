// Bench for the memory system (rtl/upp/ngage_mem.sv: upp_bus with the SDRAM
// controller, the NOR flash chips and flash_store) driven by a scripted
// Wishbone B3 master, against the SDRAM chip model, a peripheral responder
// with random wait states, and reference memories for every region of the
// map.
//
//   Vngage_mem [--seed N] [--txns N]
//
//  * classic single reads and writes with every SEL pattern (byte, halfword,
//    word) to every region, back to back and with gaps, mirrors included;
//  * bursts as the CPU makes them (4-beat incrementing line fills and
//    write-backs at 16-byte boundaries), longer linear bursts that cross a
//    line, and wrap-4 bursts from the middle of a line;
//  * CS2/CS3 read as no flash, the unmapped space reads 0 and is flagged;
//  * the peripheral bus carries the address, data and byte enables, holds
//    p_sel through p_wait, and drops it between accesses;
//  * a flash word program and a parameter-sector erase through the AMD
//    command set reach the SDRAM, and the autoselect IDs read back;
//  * the SDRAM controller starting again in the middle of a read (the
//    framework's reset) leaves the bus able to read the SDRAM;
//  * SDRAM line fills come as pairs: the fill of the row's next line is
//    answered from the read-ahead line, with what the SDRAM holds, also
//    after writes to it (direct, through a mirror, from the DMA master,
//    while the pair is still arriving), across other accesses, and never
//    across a row's end; a store answered just before a reset is still
//    carried out, and nothing of the line is used after the SDRAM
//    controller has started again;
//  * the latency of each kind of access, printed.
#include "Vngage_mem.h"
#include "verilated.h"
#include "common.h"
#include "sdram_model.h"
#include "sdram_address.h"

#include <cstring>
#include <map>
#include <string>

namespace {

constexpr uint32_t EMIF_BYTES = 256;
constexpr uint32_t ONCHIP_BACKING = 0x01000000u;
constexpr uint32_t ASIC_ROM = 0x0C000000u;

enum Region { R_CS0, R_CS1, R_EMPTY, R_EMIF, R_SDRAM, R_ONCHIP, R_PERIPH, R_UNMAPPED, R_ASIC_ROM };

Region region(uint32_t a) {
	if (a >> 28) return R_UNMAPPED;
	switch ((a >> 25) & 7) {
	case 0: return R_CS0;
	case 1: return R_CS1;
	case 2: case 3: return R_EMPTY;
	case 4: return R_EMIF;
	case 5: return R_SDRAM;
	case 6:
		if (a >= 0x0C100000u && a < 0x0C1003E8u) return R_ONCHIP;
		if (a >= 0x0C100000u) return R_PERIPH;
		return a < ASIC_ROM + 0x1000 ? R_ASIC_ROM : R_ONCHIP;
	default: return R_UNMAPPED;
	}
}

struct Beat { uint32_t adr; uint32_t dat; uint8_t sel; uint8_t cti; };
struct Txn {
	bool we = false;
	uint8_t bte = 0;
	std::vector<Beat> beats;
	std::string what;
	int safe_fill = -1; // explicit first-ACK class expectation for mode tests
};

struct Bench {
	Vngage_mem *t = new Vngage_mem;
	SdramChip chip;
	sim::Rng rng;
	uint64_t cyc = 0;

	// references
	std::vector<uint8_t> sdram = std::vector<uint8_t>((17u << 20) + 1024);
	std::vector<uint8_t> emif = std::vector<uint8_t>(EMIF_BYTES), emif_known = std::vector<uint8_t>(EMIF_BYTES, 0);
	std::map<uint32_t, uint32_t> periph;       // by word address 27:2
	uint64_t unmapped_pulses = 0, unmapped_txn_beats = 0;
	uint32_t pmm_marks = 0, cs1_marks = 0, last_mark = 0;

	// the master
	bool  raw = false;            // reads not checked; the data is kept in last_rdat
	uint32_t last_rdat = 0;
	std::vector<uint32_t> raw_beats;
	std::vector<uint64_t> raw_acks;
	std::string lat_prefix;
	bool  busy = false;
	Txn   cur;
	size_t bi = 0;
	uint64_t start = 0, beat_seen = 0;
	uint64_t acks = 0;
	uint64_t first_lat = 0, next_lat_max = 0;   // of the last burst
	uint64_t fills = 0, fills_ahead = 0;        // SDRAM line fills, and those answered without the SDRAM
	// What the read-ahead line may hold: the block after the last line
	// fill that the SDRAM answered, until a write to it. (A read or a
	// refresh may have cut the pair short, so it need not hold it.)
	bool     ra_live = false, last_ahead = false;
	uint32_t ra_blk = 0;                        // block in the module
	uint64_t ra_cyc = 0;                        // when its pair's line had been answered
	uint64_t refresh_cyc = 0, refreshes_seen = 0;   // the chip's last AUTO REFRESH
	// a refresh may cut a pair short only while its second block arrives
	bool ra_refreshed(uint64_t pair_clock) const {
		return refresh_cyc + 2 >= pair_clock && refresh_cyc <= pair_clock + 16;
	}
	static bool in_module(Region r) { return r == R_SDRAM || r == R_ONCHIP; }
	static uint32_t module_addr(uint32_t a) {
		return region(a) == R_ONCHIP ? ONCHIP_BACKING + (a & 0x1FFFFFu) : (a & 0xFFFFFFu);
	}
	static uint32_t module_blk(uint32_t a) {
		return module_addr(a) >> 4;
	}
	// latency (clocks from the beat on the bus to its ack) by region and kind
	struct Lat { uint64_t n = 0, sum = 0, min = ~0ull, max = 0; void add(uint64_t v) { n++; sum += v; min = std::min(min, v); max = std::max(max, v); } };
	std::map<std::string, Lat> lat;

	// peripheral responder
	int  p_wait_left = 0;
	bool p_prev = false;
	uint64_t p_accesses = 0;

	Bench(uint32_t seed) : chip(seed * 5 + 3), rng(seed) {
		for (uint32_t b = 0; b < sdram.size(); b += 2) {
			uint16_t v = chip.lin(sdram_physical_halfword(b));
			sdram[b] = (uint8_t)v;
			sdram[b + 1] = (uint8_t)(v >> 8);
		}
		t->clk = 0; t->reset = 1; t->sdram_init = 1; t->flash_rst_n = 1;
		t->wb_cyc = 0; t->wb_stb = 0; t->wb_we = 0; t->wb_adr = 0; t->wb_dat_i = 0; t->wb_sel = 0; t->wb_cti = 0; t->wb_bte = 0;
		t->p_rdata = 0; t->p_wait = 0;
		t->dma_cyc = 0; t->dma_stb = 0; t->dma_we = 0; t->dma_adr = 0; t->dma_dat_i = 0; t->dma_sel = 0;
		t->mdi_req = 0; t->mdi_we = 0; t->mdi_word = 0; t->mdi_wdata = 0; t->mdi_be = 0;
		t->nem4 = 0; t->pmm_overlay = 0;   // the QD's map, PMM read from CS0
		t->host_req = 0;
		t->sdram_dq_i = 0;
		t->eval();
	}
	~Bench() { t->final(); delete t; }

	// The flash images as the SDRAM chip holds them (rtl/mem/flash_store.sv
	// has the map; the bench loads nothing, so they are its power-up junk).
	uint16_t flash_half(int cs, uint32_t word) { return chip.lin(sdram_physical_halfword((cs ? 0x3000000u : 0x2000000u) + 2 * word)); }
	// the module's byte address of a flash address, or 0 for no flash there
	uint32_t flash_addr(uint32_t a) const {
		if (a >> 28) return 0;
		switch ((a >> 25) & 7) {
		case 0:
			if (t->pmm_overlay && (a & (t->nem4 ? 0x7F0000u : 0xFF0000u)) == (t->nem4 ? 0x7F0000u : 0xFF0000u)) return 0x3FF0000u | (a & 0xFFFF);
			return 0x2000000u | (a & (t->nem4 ? 0x7FFFFFu : 0xFFFFFFu));
		case 1: return 0x3000000u | (a & 0x7FFFFFu);
		case 2: return t->nem4 ? 0x2800000u | (a & 0x7FFFFFu) : 0;
		default: return 0;
		}
	}
	uint32_t flash_word(uint32_t a) {
		uint32_t h = sdram_physical_halfword(flash_addr(a & ~3u));
		return chip.lin(h) | (uint32_t)chip.lin(h + 1) << 16;
	}

	// ---------------- the reference ----------------
	// expected read data of a beat; mask: lanes whose value is known
	uint32_t expect(uint32_t a, uint8_t sel, uint32_t &mask) {
		uint32_t v = 0;
		mask = 0;
		uint32_t w = a & ~3u;
		for (int i = 0; i < 4; i++) {
			uint8_t byte = 0;
			bool known = true;
			uint32_t b = w + i;
			switch (region(a)) {
			case R_CS0: case R_CS1: byte = (uint8_t)(flash_word(a) >> (8 * i)); break;
			case R_SDRAM: case R_ONCHIP: byte = sdram[module_addr(b)]; break;
			case R_ASIC_ROM: byte = (b & 1) ? 0x47 : 0x70; break;
			case R_EMIF: byte = emif[b % EMIF_BYTES]; known = emif_known[b % EMIF_BYTES]; break;
			case R_PERIPH: { auto it = periph.find((a & 0x0FFFFFFF) >> 2); byte = it == periph.end() ? 0 : (uint8_t)(it->second >> (8 * i)); known = it != periph.end(); break; }
			default: byte = 0; break;
			}
			v |= (uint32_t)byte << (8 * i);
			if (known && (sel >> i & 1)) mask |= 0xFFu << (8 * i);
		}
		return v;
	}
	void apply_write(uint32_t a, uint8_t sel, uint32_t d) {
		uint32_t w = a & ~3u;
		for (int i = 0; i < 4; i++) {
			if (!(sel >> i & 1)) continue;
			uint8_t byte = (uint8_t)(d >> (8 * i));
			uint32_t b = w + i;
			switch (region(a)) {
			case R_SDRAM: case R_ONCHIP: sdram[module_addr(b)] = byte; break;
			case R_EMIF: emif[b % EMIF_BYTES] = byte; emif_known[b % EMIF_BYTES] = 1; break;
			default: break;   // flash writes are commands; the peripheral model keeps its own
			}
		}
	}

	// ---------------- the clock ----------------
	void drive_master() {
		if (!busy) { t->wb_cyc = 0; t->wb_stb = 0; return; }
		const Beat &b = cur.beats[bi];
		t->wb_cyc = 1; t->wb_stb = 1; t->wb_we = cur.we;
		t->wb_adr = b.adr; t->wb_dat_i = b.dat; t->wb_sel = b.sel; t->wb_cti = b.cti; t->wb_bte = cur.bte;
	}

	void tick() {
		drive_master();
		t->sdram_dq_i = chip.sample(cyc + 1);
		// the peripheral: a new access gets 0-4 wait clocks
		bool psel = t->p_sel;
		if (p_prev && !psel) sim::fail("p_sel dropped before the access completed (cycle %llu)", (unsigned long long)cyc);
		if (psel && !p_prev) p_wait_left = rng.chance(40) ? 0 : rng.range(1, 4);
		t->p_wait = psel && p_wait_left > 0;
		uint32_t pw = (t->p_addr & 0x0FFFFFFF) >> 2;
		{
			auto it = periph.find(pw);
			uint32_t v = it == periph.end() ? (uint32_t)(pw * 2654435761u) : it->second;
			if (psel && it == periph.end()) periph[pw] = v;
			// the data is only good in the clock that completes the access
			t->p_rdata = (psel && !t->p_wait) ? v : rng.u32();
		}
		t->eval();

		bool ack = t->wb_ack, err = t->wb_err;
		CHECK(!(ack && err), "Wishbone data ACK and ERR are mutually exclusive");
		bool safe_fill = t->wb_no_late_error;
		uint32_t rdat = t->wb_dat_o;
		bool p_done = psel && !t->p_wait;
		if (p_done) {
			p_accesses++;
			if (busy) {
				const Beat &b = cur.beats[bi];
				CHECK_EQ(t->p_addr, b.adr & 0x0FFFFFFF, "p_addr");
				CHECK_EQ(t->p_we, cur.we, "p_we");
				CHECK_EQ(t->p_be, b.sel, "p_be");
				if (cur.we) CHECK_EQ(t->p_wdata, b.dat, "p_wdata");
			} else {
				sim::fail("a peripheral access with no transaction on the bus");
			}
		}

		t->clk = 1;
		t->eval();
		cyc++;
		SdramPins sp;
		sp.cs_n = t->sdram_cs_n; sp.ras_n = t->sdram_ras_n; sp.cas_n = t->sdram_cas_n; sp.we_n = t->sdram_we_n;
		sp.ba = t->sdram_ba; sp.a = t->sdram_a; sp.dqm = t->sdram_dqml | t->sdram_dqmh << 1;
		sp.dq_oe = t->sdram_dq_oe != 0; sp.dq_o = t->sdram_dq_o;
		chip.edge(cyc, sp);
		if (chip.refreshes != refreshes_seen) { refreshes_seen = chip.refreshes; refresh_cyc = cyc; }
		if (t->unmapped) unmapped_pulses++;
		if (t->pmm_mark) { pmm_marks++; last_mark = t->pmm_mark_blk; }
		if (t->save_mark) { cs1_marks++; last_mark = t->save_mark_blk; }

		// the peripheral access completed at this edge
		if (p_done && cur.we) {
			uint32_t &v = periph[pw];
			for (int i = 0; i < 4; i++)
				if (t->p_be >> i & 1) v = (v & ~(0xFFu << (8 * i))) | (t->p_wdata & (0xFFu << (8 * i)));
		}
		if (psel && p_wait_left > 0) p_wait_left--;
		p_prev = psel && !p_done;

		if (ack || err) {
			if (!busy) sim::fail("ack with no transaction (cycle %llu)", (unsigned long long)cyc);
			else beat_done(rdat, err, safe_fill);
		}
		t->clk = 0;
		t->eval();
	}

	void beat_done(uint32_t rdat, bool err, bool safe_fill) {
		Beat &b = cur.beats[bi];
		Region r = region(b.adr);
		acks++;
		if (bi == 0) {
			// Only the first ACK carries the contract. Non-raw flash reads
			// are array reads; raw command/status tests give explicit classes.
			bool wrap_read = !cur.we && cur.bte == 1 && b.cti == 2 && b.sel == 15;
			int want_safe = cur.safe_fill;
			if (want_safe < 0 && (!raw || (r != R_CS0 && r != R_CS1) || !wrap_read))
				want_safe = wrap_read && (in_module(r) || r == R_ASIC_ROM || r == R_CS0 || r == R_CS1);
			if (want_safe >= 0 && safe_fill != bool(want_safe))
				sim::fail("%s: first-ACK no-late-error=%d, expected %d", cur.what.c_str(), safe_fill, want_safe);
		}
		if (err != (cur.we && r == R_ASIC_ROM))
			sim::fail("%s: unexpected ERR=%d at %08x", cur.what.c_str(), err, b.adr);
		if (r == R_UNMAPPED) unmapped_txn_beats++;
		if (cur.we) {
			apply_write(b.adr, b.sel, b.dat);
		} else if (raw) {
			last_rdat = rdat;
			raw_beats.push_back(rdat);
			raw_acks.push_back(cyc);
		} else {
			uint32_t mask;
			uint32_t want = expect(b.adr, b.sel, mask);
			if ((rdat & mask) != (want & mask))
				sim::fail("%s: beat %zu read %08x sel %x: got %08x, want %08x (mask %08x, cycle %llu)", cur.what.c_str(), bi,
					b.adr, b.sel, rdat, want, mask, (unsigned long long)cyc);
		}
		static const char *rn[] = {"cs0", "cs1", "empty", "emif", "sdram", "onchip", "periph", "unmapped", "ASIC ROM"};
		std::string k = lat_prefix + rn[r] + (cur.we ? " write" : " read") + (cur.beats.size() > 1 ? (bi == 0 ? " burst first" : " burst next") : "");
		lat[k].add(cyc - 1 - beat_seen);
		if (bi == 0) { first_lat = cyc - 1 - beat_seen; next_lat_max = 0; }
		else next_lat_max = std::max(next_lat_max, cyc - 1 - beat_seen);
		if (cur.we && in_module(r) && module_blk(b.adr) == ra_blk) ra_live = false;
		// Flash lines use the read-ahead line too: a line fill the SDRAM
		// answered (its first word takes longer) leaves the next flash block
		// there, any other read may cut a pair short, a command drops it.
		if (flash_addr(b.adr) && bi + 1 == cur.beats.size()) {
			if (cur.we) ra_live = false;
			else if (cur.bte == 1 && cur.beats.size() == 4 && first_lat > 9) {
				ra_live = ((b.adr >> 4) & 63) != 63;
				ra_blk = (flash_addr(b.adr) >> 4) + 1;
				ra_cyc = cyc;
			}
		}
		if (bi == 3 && !cur.we && cur.bte == 1 && cur.beats.size() == 4 && in_module(r)) {
			fills++;
			// the SDRAM's words come every other clock, the read-ahead line's every clock
			last_ahead = next_lat_max == 0;
			if (last_ahead) {
				fills_ahead++;
				if (!ra_live || ra_blk != module_blk(b.adr))
					sim::fail("%s at %08x: answered from a read-ahead line that cannot hold it (cycle %llu)", cur.what.c_str(), b.adr, (unsigned long long)cyc);
			} else if (((b.adr >> 4) & 63) != 63) {
				ra_live = true;
				ra_blk = module_blk(b.adr) + 1;
				ra_cyc = cyc;
			}
		}
		beat_seen = cyc;
		if (++bi == cur.beats.size()) busy = false;
	}

	void run(const Txn &x) {
		cur = x;
		bi = 0;
		busy = true;
		if (raw) { raw_beats.clear(); raw_acks.clear(); }
		start = beat_seen = cyc;
		uint64_t limit = cyc + 20000;
		while (busy && cyc < limit) tick();
		if (busy) { sim::fail("%s at %08x: no answer", x.what.c_str(), x.beats[bi].adr); busy = false; }
	}

	// one classic write from the DMA master, with the CPU's port idle
	void dma_write(uint32_t a, uint8_t sel, uint32_t d) {
		t->dma_cyc = 1; t->dma_stb = 1; t->dma_we = 1; t->dma_adr = a; t->dma_dat_i = d; t->dma_sel = sel;
		uint64_t limit = cyc + 20000;
		bool done = false;
		while (!done && cyc < limit) {
			drive_master();
			t->eval();
			done = t->dma_ack;
			if (t->dma_err) sim::fail("DMA write at %08x: ERR", a);
			tick();
		}
		if (!done) sim::fail("DMA write at %08x: no answer", a);
		t->dma_cyc = 0; t->dma_stb = 0; t->dma_we = 0;
		apply_write(a, sel, d);
		if (in_module(region(a)) && module_blk(a) == ra_blk) ra_live = false;
		tick();
	}

	void run_class(Txn x, bool safe_fill) {
		x.safe_fill = safe_fill;
		run(x);
	}

	// ---------------- transactions ----------------
	Txn single(bool we, uint32_t a, uint8_t sel, uint32_t d, const char *what) {
		Txn x;
		x.we = we;
		x.beats.push_back({a, d, sel, (uint8_t)(rng.chance(50) ? 0 : 7)});
		x.what = what;
		return x;
	}
	Txn burst(bool we, uint32_t a, int n, uint8_t bte, const char *what) {
		Txn x;
		x.we = we;
		x.bte = bte;
		x.what = what;
		for (int i = 0; i < n; i++) {
			x.beats.push_back({a, rng.u32(), 0xF, (uint8_t)(i == n - 1 ? 7 : 2)});
			switch (bte) {
			case 1: a = (a & ~0xFu) | ((a + 4) & 0xF); break;
			case 2: a = (a & ~0x1Fu) | ((a + 4) & 0x1F); break;
			case 3: a = (a & ~0x3Fu) | ((a + 4) & 0x3F); break;
			default: a += 4;
			}
		}
		return x;
	}

	uint32_t rand_addr(Region r) {
		uint32_t u = rng.u32();
		switch (r) {
		case R_CS0: return (rng.chance(10) ? 0x01000000u : 0) | (u & 0x3FFFC) | (rng.chance(30) ? (u & 0xFF0000) : 0);
		case R_CS1: return 0x02000000u | (rng.chance(10) ? 0x01000000u : 0) | (u & 0x1FFFC);
		case R_EMPTY: return 0x04000000u | (u & 0x03FFFFFC);
		case R_EMIF: return 0x08000000u | (u & 0xFC) | (rng.chance(10) ? (u & 0x01FFFF00) : 0);
		case R_SDRAM: return 0x0A000000u | (rng.chance(10) ? 0x01000000u : 0) | (rng.chance(70) ? (u & 0xFFFC) : (u & 0xFFFFFC));
		case R_ONCHIP: return 0x0C010000u + (u & 0x0007FFFCu);
		case R_PERIPH: return (rng.chance(70) ? 0x0C100000u : 0x0D000000u) | (u & 0x000FFFFC);
		default: return rng.chance(50) ? (0x0E000000u | (u & 0x01FFFFFC)) : (0x10000000u | (u & 0xEFFFFFFC));
		}
	}
	uint8_t rand_sel(uint32_t &a) {
		int k = rng.range(0, 9);
		if (k < 5) return 0xF;
		if (k < 8) return (uint8_t)(3 << (2 * rng.range(0, 1)));
		return (uint8_t)(1 << rng.range(0, 3));
	}
	Region rand_region(bool writes_ok) {
		int k = rng.range(0, 99);
		if (k < 35) return R_SDRAM;
		if (k < 55) return R_ONCHIP;
		if (k < 68) return R_CS0;
		if (k < 73) return R_CS1;
		if (k < 78) return R_EMIF;
		if (k < 90) return R_PERIPH;
		if (k < 95) return R_EMPTY;
		(void)writes_ok;
		return R_UNMAPPED;
	}

	// line fills up a buffer as a cache makes them, with writes in between
	// that may be to the line read ahead (directly or through a mirror)
	void walk() {
		bool oc_ram = rng.chance(30);
		uint32_t base = oc_ram ? (0x0C010000u | (rng.u32() & 0x7FFF0)) : (0x0A000000u | (rng.u32() & 0xFFF0));
		// often up to a row's end
		if (rng.chance(30)) base = (base & ~0x3F0u) | 0x3C0u;
		for (int i = 0, n = rng.range(2, 7); i < n; i++) {
			uint32_t a = base + 16 * i;
			uint32_t mirror = !oc_ram && rng.chance(50) ? 0x01000000u : 0;
			run(burst(false, (a + 4 * rng.range(0, 3)) | (rng.chance(20) ? mirror : 0), 4, 1, "walk fill"));
			if (rng.chance(50)) for (int g = 0, k = rng.range(1, 24); g < k; g++) tick();
			int w = rng.range(0, 99);
			uint32_t t2 = (rng.chance(70) ? a + 16 : a + 16 * rng.range(-2, 3)) | (rng.chance(40) ? mirror : 0);
			if (w < 15) { uint32_t x = t2 + 4 * rng.range(0, 3); uint8_t sel = rand_sel(x); run(single(true, x, sel, rng.u32(), "walk write")); }
			else if (w < 22) run(burst(true, t2 & ~0xFu, 4, 0, "walk write-back"));
			else if (w < 30) random_txn();
		}
	}

	void random_txn() {
		if (rng.chance(4)) { walk(); return; }
		Region r = rand_region(true);
		bool flash = r == R_CS0 || r == R_CS1;
		bool we = !flash && rng.chance(40);
		bool can_burst = r == R_SDRAM || r == R_ONCHIP || flash || r == R_EMIF;
		uint32_t a = rand_addr(r);
		if (can_burst && rng.chance(40)) {
			int k = rng.range(0, 9);
			if (k < 6) run(burst(we, a & ~0xFu, 4, 0, we ? "line write-back" : "line fill"));
			else if (k < 8) run(burst(we, a, rng.range(2, 10), 0, we ? "linear write burst" : "linear read burst"));
			else run(burst(we, a, 4, 1, we ? "wrap-4 write burst" : "wrap-4 read burst"));
		} else {
			uint8_t sel = rand_sel(a);
			run(single(we, a, sel, rng.u32(), we ? "single write" : "single read"));
		}
		if (rng.chance(30)) for (int i = 0, n = rng.range(1, 8); i < n; i++) tick();
	}
};

// Three outstanding masters. Each device keeps its request active
// across a change of owner, then supplies the next beat without a gap.
// CPU traffic uses another block and checks each response as usual.
static void device_contention(Bench &b) {
	constexpr uint32_t dma = 0x0A041300, mdi = 0x0C100100;
	uint32_t expected[2] = {0x10203040, 0x89ABCDEF};
	b.run(b.single(true, dma, 15, expected[0], "DMA initial word"));
	b.run(b.single(true, mdi, 15, expected[1], "MDI initial word"));
	auto *t = b.t;
	for (unsigned trial = 0; trial < 32; trial++) {
		b.cur = b.burst(false, 0x0A020000 + 16 * trial, 4, 1, "CPU alongside DMA and MDI");
		b.bi = 0;
		b.busy = true;
		b.start = b.beat_seen = b.cyc;
		for (unsigned i = 0; i < trial % 6; i++) b.tick();
		unsigned step[2] = {};
		const uint64_t limit = b.cyc + 20000;
		while ((step[0] < 4 || step[1] < 4 || b.busy) && b.cyc < limit) {
			uint8_t sel[2] = {uint8_t(1 << (trial & 3)), uint8_t(1 << ((trial + 1) & 3))};
			uint32_t word[2] = {0x01010101u * (trial + step[0]), 0x80808080u ^ (0x01010101u * (trial + step[1]))};
			t->dma_cyc = t->dma_stb = step[0] < 4;
			t->dma_adr = dma;
			t->dma_we = !(step[0] & 1);
			t->dma_sel = t->dma_we ? sel[0] : 15;
			t->dma_dat_i = word[0];
			t->mdi_req = step[1] < 4;
			t->mdi_word = (mdi >> 2) & 255;
			t->mdi_we = !(step[1] & 1);
			t->mdi_be = t->mdi_we ? sel[1] : 15;
			t->mdi_wdata = word[1];
			b.drive_master();
			t->eval();
			CHECK(!t->dma_err && !t->mdi_err, "device access succeeded");
			CHECK(t->dma_ack + t->mdi_ack + t->wb_ack <= 1, "only the owner gets ACK");
			for (unsigned n = 0; n < 2; n++) if (n ? t->mdi_ack : t->dma_ack) {
				CHECK(step[n] < 4, "no replay of an answered request");
				if (step[n] & 1) {
					CHECK_EQ(n ? t->mdi_rdata : t->dma_dat_o, expected[n], "device reads its partial write");
				} else {
					uint32_t mask = 0xFFu << (8 * ((trial + n) & 3));
					expected[n] = (expected[n] & ~mask) | (word[n] & mask);
					b.apply_write(n ? mdi : dma, sel[n], word[n]);
				}
				step[n]++;
			}
			b.tick();
		}
		t->dma_cyc = t->dma_stb = t->mdi_req = 0;
		CHECK(!b.busy && step[0] == 4 && step[1] == 4, "all three masters completed");
		b.run(b.single(false, dma, 15, 0, "CPU checks DMA word"));
		b.run(b.single(false, mdi, 15, 0, "CPU checks MDI word"));
	}
}

// Cross a 16-byte boundary with partial writes from every starting word.
// A wrap-4 stays in its block. Longer wraps can revisit the first block.
// Read back the entire region to catch old byte enables or clobbered lanes.
void masked_write_bursts(Bench &b) {
	for (uint32_t base : {0x0A018000u, 0x0C018000u}) {
		for (int bte = 0; bte < 4; bte++) {
			int count = bte == 0 ? 10 : 2 << bte;
			for (int off = 0; off < 4; off++) {
				b.run(b.burst(true, base, 16, 0, "prefill SDRAM blocks"));
				Txn x = b.burst(true, base + 4 * off, count, bte, "masked SDRAM burst");
				for (int i = 0; i < count; i++)
					x.beats[i].sel = 1u << ((i + i / 4 + off) & 3);
				b.run(x);
				// Check the read cursor in the same burst order, even
				// across a block boundary with the current line still filling.
				b.run(b.burst(false, base + 4 * off, count, bte, "SDRAM burst order"));
				b.run(b.burst(false, base, 16, 0, "masked SDRAM readback"));
			}
		}
	}
}

// The read-ahead line. A line fill of the SDRAM is a pair read; the fill of
// the row's next line is then answered without the SDRAM (its first beat two
// clocks after it is seen, the others a clock apart), unless that line may
// have been written since. Every word read is checked against the reference
// as always; here the clocks say which way each fill was answered.
void read_ahead(Bench &b) {
	const uint64_t AHEAD = 2;
	uint64_t lost = 0, used = 0;
	bool disturbed = false;      // a refresh cut a pair short: the fills after it are not as written here
	auto fill = [&](uint32_t a, int ahead, const char *what) {
		bool held = b.ra_live && b.ra_blk == Bench::module_blk(a);
		const uint64_t pair_clock = b.ra_cyc;
		bool cut = b.ra_refreshed(pair_clock);
		b.run(b.burst(false, a, 4, 1, what));
		if (b.last_ahead) {
			used++;
			// (with no word of its pair still to come)
			if (ahead == 1) CHECK_EQ(b.first_lat, AHEAD, "first beat from the read-ahead line");
		} else if (held) {
			// On a back-to-back fill the refresh can start during b.run().
			cut = cut || b.ra_refreshed(pair_clock);
			if (!cut) sim::fail("%s at %08x: not answered from the read-ahead line (%llu clocks)", what, a, (unsigned long long)b.first_lat);
			else { lost++; disturbed = true; }
		}
		if (ahead >= 0 && !disturbed) CHECK(b.last_ahead == bool(ahead), "%s at %08x: first beat after %llu clocks", what, a, (unsigned long long)b.first_lat);
	};
	auto quiet = [&]() { for (int i = 0; i < 40; i++) b.tick(); };
	const std::vector<uint32_t> bases = {0x0A012340u, 0x0A7FF000u, 0x0B0A0800u, 0x0C001200u, 0x0C0C8400u};
	for (uint32_t B : bases) {
		disturbed = false;
		bool oc = (B >> 24) == 0x0C;
		uint32_t mirror = oc ? B : B ^ 0x01000000u;
		for (int i = 0; i < 12; i++) b.run(b.burst(true, B + 16 * i, 4, 0, "read-ahead set-up"));
		// a walk: every second fill comes from the line read ahead
		quiet();
		for (int i = 0; i < 8; i++) { fill(B + 16 * i + 4 * (i & 3), i & 1, "walk"); quiet(); }
		disturbed = false;
		// the same back to back: the second half is still arriving when the next fill asks
		for (int i = 0; i < 8; i++) { fill(B + 16 * i + 4 * (i & 3), -1, "walk, no gaps"); }
		disturbed = false;
		// the line stays through reads elsewhere and writes to other lines
		quiet(); fill(B, 0, "first"); quiet();
		b.run(b.single(false, B + 0x400, 0xF, 0, "read elsewhere"));
		b.run(b.burst(false, B + 0x800, 6, 0, "linear read elsewhere"));
		b.run(b.single(true, B + 0x20, 0xF, 0x11111111, "write to the line after"));
		b.run(b.single(true, B + 0xC, 0xF, 0x22222222, "write to the line before"));
		b.run(b.burst(true, B + 0x40, 4, 0, "write-back elsewhere"));
		quiet(); fill(B + 0x14, 1, "kept"); quiet();
		// ... and is dropped by every kind of write to it
		for (int k = 0; k < 6; k++) {
			disturbed = false;
			quiet(); fill(B + 8, 0, "first"); if (k < 4) quiet();
			switch (k) {
			case 0: b.run(b.single(true, B + 0x18, 0x4, 0x00AB0000, "byte write to the line")); break;
			case 1: b.run(b.single(true, mirror + 0x1C, 0xF, 0x33333333, "write through a mirror")); break;
			case 2: b.run(b.burst(true, B + 0x10, 4, 0, "write-back of the line")); break;
			case 3: if (B & 0x100) b.dma_write(mirror + 0x14, 0x8, 0x77000000); else b.dma_write(B + 0x10, 0xF, 0x66666666);
			        b.run(b.burst(true, B + 0x8, 5, 0, "write burst running into the line")); break;
			case 4: b.run(b.single(true, B + 0x10, 0x3, 0x00004444, "write while the pair arrives")); break;
			default: b.run(b.burst(true, mirror + 0x10, 4, 1, "write-back while the pair arrives")); break;
			}
			if (k & 1) quiet();
			fill(B + 0x10 + 4 * (k & 3), 0, "after a write to the line");
		}
		disturbed = false;
		// read it twice: the line is still there after it has been used
		quiet(); fill(B, 0, "first"); quiet(); fill(B + 0x10, 1, "used"); quiet(); fill(B + 0x10, 1, "used again");
		disturbed = false;
		// a row's last line has no next line
		uint32_t E = (B & ~0x3FFu) | 0x3F0u;
		b.run(b.burst(true, E, 4, 0, "row end set-up"));
		b.run(b.burst(true, E + 16, 4, 0, "row end set-up"));
		quiet(); fill(E - 16, 0, "before the row's last"); quiet(); fill(E, 1, "the row's last"); quiet();
		fill(E, 1, "the row's last again"); quiet(); fill(E + 16, 0, "the next row's first");
		b.run(b.single(false, E + 16, 0xF, 0, "single read"));
		// ... also when the SDRAM answers its fill: no pair is read there
		b.run(b.single(true, E + 4, 0xF, 0x55555555, "write to the row's last"));
		quiet(); fill(E + 8, 0, "the row's last, from the SDRAM"); quiet(); fill(E + 16, 0, "the next row's first");
		quiet(); fill(E & ~0x3FFu, 0, "the row's first");
		// a write from the DMA master drops the line like any other
		disturbed = false;
		quiet(); fill(B, 0, "first"); quiet();
		b.dma_write(B + 0x18, 0x2, 0x0000CD00);
		fill(B + 0x1C, 0, "after a DMA write to the line");
		quiet(); fill(B + 0x34, 0, "first"); b.dma_write(mirror + 0x40, 0xF, 0x88888888);
		fill(B + 0x40, 0, "after a DMA write while the pair arrives");
		// A store that was answered is carried out through a reset of the
		// guest, also when it waits for a pair read's second block.
		for (int gap = 0; gap < 12; gap++) {
			quiet(); fill(B + 0x40, -1, "before a reset");
			uint32_t v = 0xA5000000u | (B & 0xFFFF00) | gap;
			b.run(b.single(true, B + 0x60 + 4 * (gap & 3), 0xF, v, "store before a reset"));
			for (int i = 0; i < gap; i++) b.tick();
			b.t->reset = 1; for (int i = 0; i < 6; i++) b.tick(); b.t->reset = 0; b.tick();
			b.ra_live = false;      // the reset drops the line
			b.run(b.single(false, B + 0x60 + 4 * (gap & 3), 0xF, 0, "read after a reset"));
			fill(B + 0x50, -1, "after a reset");
		}
	}
	CHECK(used >= 10 * bases.size() && lost < 10, "the read-ahead line was used %llu times and lost to a refresh %llu times", (unsigned long long)used, (unsigned long long)lost);
	// The SDRAM controller starts again in the middle of a read (the
	// framework's reset): the words it owed never come, and the bus must
	// not wait for them afterwards.
	for (int at = 1; at < 16; at += 2) {
		for (int i = 0; i < 40; i++) b.tick();
		b.cur = b.burst(false, bases[0] + 0x100, 4, 1, "fill cut by a restart");
		b.bi = 0; b.busy = true; b.start = b.beat_seen = b.cyc;
		for (int i = 0; i < at; i++) b.tick();
		b.busy = false;
		// (the controller's power-up wait leaves the chip without a refresh
		// and with its rows open for 200 us, which the chip model reports:
		// that is the restart itself, not what is tested here)
		int chip_errors = b.chip.errors;
		bool chip_quiet = b.chip.quiet;
		b.chip.quiet = true;
		b.t->reset = 1; b.t->sdram_init = 1;
		for (int i = 0; i < 4; i++) b.tick();
		b.t->sdram_init = 0;
		uint64_t limit = b.cyc + 40000;
		while (!b.t->sdram_ready && b.cyc < limit) b.tick();
		CHECK(b.t->sdram_ready, "SDRAM not ready after a restart");
		b.chip.errors = chip_errors;
		b.chip.quiet = chip_quiet;
		b.tick(); b.tick();
		b.t->reset = 0; b.tick();
		b.ra_live = false;
		b.run(b.single(false, bases[0] + 0x104, 0xF, 0, "read after a restart"));
		fill(bases[0] + 0x100, -1, "fill after a restart");
		fill(bases[0] + 0x110, -1, "fill after a restart");
	}
	printf("read-ahead line: walks, kept and dropped lines, mirrors and row ends passed (%llu fills from it, %llu lost to a refresh)\n",
		(unsigned long long)used, (unsigned long long)lost);
}

// The SDRAM controller starts again in the middle of a read (sdram_init,
// the framework's reset or a PLL unlock): the words it owed never come, and
// the bus must not wait for them afterwards.
void restart_mid_read(Bench &b) {
	for (int at = 1; at < 16; at += 2) for (int line = 0; line < 2; line++) {
		for (int i = 0; i < 40; i++) b.tick();
		b.cur = line ? b.burst(false, 0x0A012440u, 4, 1, "fill cut by a restart") : b.single(false, 0x0A012448u, 0xF, 0, "read cut by a restart");
		b.bi = 0; b.busy = true; b.start = b.beat_seen = b.cyc;
		for (int i = 0; i < at; i++) b.tick();
		b.busy = false;
		// (the controller's power-up wait leaves the chip without a refresh
		// and with its rows open for 200 us, which the chip model reports:
		// that is the restart itself, not what is tested here)
		int chip_errors = b.chip.errors;
		bool chip_quiet = b.chip.quiet;
		b.chip.quiet = true;
		b.t->reset = 1; b.t->sdram_init = 1;
		for (int i = 0; i < 4; i++) b.tick();
		b.t->sdram_init = 0;
		uint64_t limit = b.cyc + 40000;
		while (!b.t->sdram_ready && b.cyc < limit) b.tick();
		CHECK(b.t->sdram_ready, "SDRAM not ready after a restart");
		b.chip.errors = chip_errors;
		b.chip.quiet = chip_quiet;
		b.tick(); b.tick();
		b.t->reset = 0; b.tick();
		b.ra_live = false;      // the reset drops the read-ahead line
		b.run(b.single(false, 0x0A012444u, 0xF, 0, "read after a restart"));
		b.run(b.burst(false, 0x0A012440u, 4, 1, "fill after a restart"));
	}
	printf("SDRAM controller restarts in the middle of a read: the bus reads on\n");
}

// the AMD command set on CS0 through the bus: autoselect, a word program, a
// parameter-sector erase
void flash_commands(Bench &b) {
	auto w16 = [&](uint32_t word, uint16_t v) { b.run(b.single(true, 2 * word, (word & 1) ? 0xC : 0x3, (uint32_t)v * 0x10001u, "flash command")); };
	// status and ID reads are checked here, not against the array
	auto r16 = [&](uint32_t word) -> uint16_t {
		b.raw = true;
		b.run(b.single(false, 2 * word, (word & 1) ? 0xC : 0x3, 0, "flash status"));
		b.raw = false;
		return (uint16_t)(b.last_rdat >> ((word & 1) * 16));
	};
	auto unlock = [&]() { w16(0x555, 0xAA); w16(0x2AA, 0x55); };

	// autoselect
	unlock(); w16(0x555, 0x90);
	CHECK_EQ(r16(0), 0x00EC, "CS0 manufacturer ID through the bus");
	CHECK_EQ(r16(1), 0x22F8, "CS0 device ID through the bus");
	w16(0, 0xF0);

	// program a word in the top parameter sector (4K words at 0x7FF000):
	// only 1s may become 0s; data polling on DQ7 until it shows the data
	uint32_t pa = 0x7FF123;
	uint16_t old = b.flash_half(0, pa), val = (uint16_t)(old & 0x5AA5);
	unlock(); w16(0x555, 0xA0); w16(pa, val);
	int polls = 0;
	while (((r16(pa) ^ val) & 0x80) && polls < 2000) polls++;
	CHECK(polls > 0, "no busy status after a program");
	CHECK_EQ(b.flash_half(0, pa), val, "programmed word in SDRAM");
	b.run(b.single(false, 2 * pa, 0xC, 0, "read after program"));
	printf("flash program: %d status polls\n", polls);

	// erase that sector: every word becomes 0xFFFF
	unlock(); w16(0x555, 0x80); unlock(); w16(0x7FF000, 0x30);
	polls = 0;
	while (r16(0x7FF000) != 0xFFFF && polls < 200000) polls++;
	int bad = 0;
	for (uint32_t a = 0x7FF000; a < 0x800000; a++) if (b.flash_half(0, a) != 0xFFFF) bad++;
	CHECK_EQ(bad, 0, "words of the erased sector in SDRAM not 0xFFFF");
	b.run(b.burst(false, 2 * 0x7FF100, 4, 0, "line fill after erase"));
	printf("flash erase: %d status polls, %llu clocks so far\n", polls, (unsigned long long)b.cyc);
}

// Directed checks for the array reads that go straight to the SDRAM and for
// the fallback to the chips' own halfword engine:
//  * read-array line bursts (linear and wrap-4 from all 4 critical-word
//    offsets, on an open row, after a row conflict and from the read-ahead
//    line, CS0/CS1 and their address mirrors), whole words and halfwords
//    checked word for word against what the SDRAM holds;
//  * line bursts while a chip is in autoselect, CFI, program-busy status,
//    read-while-write in another bank, and erase-busy/erase-suspend status;
//  * bursts that cross a chip window boundary (CS1 -> CS2/CS3 empty window in
//    both read-array and status modes, and CS0 -> CS1).
void flash_line_bursts(Bench &b) {
	auto settle_idle = [&]() { for (int i = 0; i < 40; i++) b.tick(); };
	auto w16_at = [&](uint32_t base, uint32_t word, uint16_t v) {
		b.run(b.single(true, base + 2 * word, (word & 1) ? 0xC : 0x3, (uint32_t)v * 0x10001u, "flash cmd"));
	};
	auto r16_at = [&](uint32_t base, uint32_t word) -> uint16_t {
		b.raw = true;
		b.run(b.single(false, base + 2 * word, (word & 1) ? 0xC : 0x3, 0, "flash halfword read"));
		b.raw = false;
		return (uint16_t)(b.last_rdat >> ((word & 1) * 16));
	};
	// Read a 32-bit word via two halfword reads, and check it
	auto r32_halfpath = [&](uint32_t byte_addr) -> uint32_t {
		uint32_t w = byte_addr & ~3u;
		b.raw = true;
		b.run(b.single(false, w, 0x3, 0, "halfpath lo"));
		uint32_t lo = b.last_rdat & 0xFFFFu;
		b.run(b.single(false, w, 0xC, 0, "halfpath hi"));
		uint32_t hi = (b.last_rdat >> 16) & 0xFFFFu;
		b.raw = false;
		CHECK_EQ(lo | (hi << 16), b.flash_word(w), "halfword reads vs the SDRAM");
		return lo | (hi << 16);
	};
	auto unlock_at = [&](uint32_t base) { w16_at(base, 0x555, 0xAA); w16_at(base, 0x2AA, 0x55); };

	// The first word of a fill waits for the bus capture, the slot phase
	// and the SDRAM; the others follow at two x16 slots a word, without a
	// bubble. ("first": the clocks before the last beat's eighteen.)
	auto check_fill = [&](uint64_t elapsed, uint64_t first_max, const char *what) {
		const bool refreshed = b.refresh_cyc + elapsed + 12 >= b.cyc;
		CHECK_EQ(b.raw_acks.size(), 4u, "flash line beat count");
		for (size_t i = 1; i < b.raw_acks.size(); i++)
			CHECK_EQ(b.raw_acks[i] - b.raw_acks[i-1], 6u, "two flash slots per word");
		CHECK(elapsed >= 24 && (refreshed || elapsed <= first_max + 18), "%s: a flash fill took %llu clocks", what, (unsigned long long)elapsed);
	};

	// 1. Quiet-bus clocks of a 4-beat line in read-array mode, and every
	//    word against the SDRAM.
	uint32_t bases[] = {
		0x00020000u, // CS0 canonical
		0x01020000u, // CS0 +16 MB: the second half of its 32 MB window
		0x02010000u, // CS1 canonical
		0x02810000u, // CS1 +8 MB mirror
		0x03810000u  // CS1 +24 MB mirror
	};
	uint64_t row_miss = 0, row_hit = 0, ahead = 0, word_clks = 0, half_clks = 0;
	auto timed = [&](const Txn &x) {
		settle_idle();
		b.raw = true;
		uint64_t c0 = b.cyc;
		b.run(x);
		b.raw = false;
		return b.cyc - c0;
	};
	auto check_words = [&](uint32_t base, int off, const char *what) {
		for (int i = 0; i < 4; i++) CHECK_EQ(b.raw_beats[i], b.flash_word(base + 4 * ((off + i) & 3)), what);
	};

	for (size_t bi = 0; bi < sizeof(bases) / sizeof(bases[0]); bi++) {
		const uint32_t base = bases[bi] + (uint32_t)(bi * 0x100u);
		for (int off = 0; off < 4; off++) {
			// another row of the same bank, then the line, then its row again
			b.run(b.single(false, base ^ 0x00400000u, 0xF, 0, "open another row"));
			uint64_t dt = timed(b.burst(false, base, 4, 0, "flash line burst"));
			check_fill(dt, 23, "row conflict");
			check_words(base, 0, "line after a row conflict");
			row_miss = std::max(row_miss, dt);
			dt = timed(b.burst(false, base + 0x20, 4, 0, "flash line burst"));
			check_fill(dt, 17, "open row");
			check_words(base + 0x20, 0, "line of an open row");
			row_hit = std::max(row_hit, dt);

			// a cache's fill from each critical word, and the next line's,
			// which came with it
			Txn wrap = b.burst(false, base + 0x40 + 4 * off, 4, 1, "flash wrap-4 burst");
			wrap.safe_fill = 1;
			dt = timed(wrap);
			check_fill(dt, 17, "wrap-4");
			check_words(base + 0x40, off, "wrap-4 burst");
			wrap = b.burst(false, base + 0x50 + 4 * off, 4, 1, "flash wrap-4 burst read ahead");
			wrap.safe_fill = 1;
			dt = timed(wrap);
			check_fill(dt, 11, "read ahead");
			check_words(base + 0x50, off, "wrap-4 burst read ahead");
			ahead = std::max(ahead, dt);
		}

		// A word takes two slots, a halfword one.
		for (int w = 0; w < 4; w++) {
			b.run(b.single(false, base + 0x100, 0xF, 0, "open the row"));
			Txn one = b.single(false, base + 4 * w, 15, 0, "classic word");
			one.safe_fill = 0;
			uint64_t dt = timed(one);
			CHECK_EQ(b.last_rdat, b.flash_word(base + 4 * w), "classic word");
			word_clks = std::max(word_clks, dt);
			for (int half = 0; half < 2; half++) {
				dt = timed(b.single(false, base + 4 * w, half ? 0xC : 0x3, 0, "classic halfword"));
				CHECK_EQ(b.last_rdat >> (16 * half) & 0xFFFF, b.flash_word(base + 4 * w) >> (16 * half) & 0xFFFF, "classic halfword");
				half_clks = std::max(half_clks, dt);
			}
			r32_halfpath(base + 0x200 + 4 * w);
		}
	}
	CHECK(word_clks < 30 && half_clks < 28, "single flash reads took up to %llu clocks", (unsigned long long)word_clks);

	// 2. Line bursts in non-read-array modes (must take the halfword path):
	// 2a. Autoselect mode on CS0 and CS1 (linear and wrap-4)
	for (int cs = 0; cs < 2; cs++) {
		uint32_t base = cs ? 0x02000000u : 0x00000000u;
		uint16_t dev_id = cs ? 0x22FAu : 0x22F8u;
		unlock_at(base); w16_at(base, 0x555, 0x90);
		b.raw = true;
		b.run(b.burst(false, base, 4, 0, "autoselect linear burst"));
		std::vector<uint32_t> auto_lin = b.raw_beats;
		b.run_class(b.burst(false, base + 4, 4, 1, "autoselect wrap-4 burst"), false);
		std::vector<uint32_t> auto_wrap = b.raw_beats;
		b.raw = false;
		CHECK_EQ(auto_lin[0], 0x000000ECu | ((uint32_t)dev_id << 16), "autoselect burst word 0 (mfg + dev)");
		CHECK_EQ(auto_lin[1], 0x00000000u, "autoselect burst word 1 (lock=0)");
		CHECK_EQ(auto_wrap[0], auto_lin[1], "autoselect wrap-4 beat 0 (+4)");
		CHECK_EQ(auto_wrap[3], auto_lin[0], "autoselect wrap-4 beat 3 (+0)");
		w16_at(base, 0, 0xF0);
		// Immediately after F0 returns to read-array mode, a wrap-4 burst must read array data
		b.raw = true;
		b.run_class(b.burst(false, base + 8, 4, 1, "array wrap-4 after F0"), true);
		std::vector<uint32_t> after_f0 = b.raw_beats;
		b.raw = false;
		for (int i = 0; i < 4; i++) {
			uint32_t widx = (2 + i) & 3;
			CHECK_EQ(after_f0[i], r32_halfpath(base + 4 * widx), "array wrap-4 after F0 vs halfword path");
		}
	}

	// 2b. CFI mode on CS0
	w16_at(0, 0x55, 0x98);
	b.raw = true;
	b.run(b.burst(false, 2 * 0x10, 4, 0, "CFI linear burst"));
	std::vector<uint32_t> cfi_beats = b.raw_beats;
	b.raw = false;
	CHECK_EQ(cfi_beats[0], 0x00520051u, "CFI burst 'Q','R'");
	CHECK_EQ(cfi_beats[1], 0x00020059u, "CFI burst 'Y',0x02");
	w16_at(0, 0, 0xF0);

	// 2c. Program status mode (busy bank) and read-while-write (other bank)
	uint32_t pa = 0x7FF120; // top parameter sector in bank 15
	uint16_t old_w = b.flash_half(0, pa), new_w = (uint16_t)(old_w & 0x3CC3u);
	// Have the line in the read-ahead line before programming
	b.run(b.burst(false, 2 * (pa & ~7u) - 16, 4, 1, "line fill before program"));
	unlock_at(0); w16_at(0, 0x555, 0xA0); w16_at(0, pa, new_w);
	// Immediately do a 4-beat burst in the busy bank: must use S_FLASH status reads
	b.raw = true;
	b.run_class(b.burst(false, 2 * (pa & ~7u), 4, 1, "program status burst"), false);
	std::vector<uint32_t> pstat = b.raw_beats;
	b.raw = false;
	for (int i = 0; i < 4; i++) {
		uint16_t lo = (uint16_t)pstat[i], hi = (uint16_t)(pstat[i] >> 16);
		// In program status, DQ6 (bit 6) toggles on every halfword read
		CHECK_EQ((lo ^ hi) & 0x0040u, 0x0040u, "program status burst DQ6 toggles between halves");
		if (i > 0) {
			uint16_t prev_hi = (uint16_t)(pstat[i - 1] >> 16);
			CHECK_EQ((prev_hi ^ lo) & 0x0040u, 0x0040u, "program status burst DQ6 toggles between beats");
		}
	}
	while (((r16_at(0, pa) ^ new_w) & 0x80) != 0) {}
	// Verify coherent line burst after program against halfword path
	b.raw = true;
	b.run_class(b.burst(false, 2 * (pa & ~7u) + 4, 4, 1, "wrap-4 burst after program"), true);
	std::vector<uint32_t> post_prog = b.raw_beats;
	b.raw = false;
	for (int i = 0; i < 4; i++) {
		uint32_t widx = (1 + i) & 3;
		CHECK_EQ(post_prog[i], r32_halfpath(2 * (pa & ~7u) + 4 * widx), "coherent wrap-4 after program");
	}

	// 2d. Erase status burst and erase-suspend burst
	unlock_at(0); w16_at(0, 0x555, 0x80); unlock_at(0); w16_at(0, 0x7FF000, 0x30);
	b.raw = true;
	b.run_class(b.burst(false, 2 * 0x7FF008, 4, 1, "erase status wrap-4 burst"), false);
	std::vector<uint32_t> estat = b.raw_beats;
	b.raw = false;
	for (int i = 0; i < 4; i++) {
		uint16_t lo = (uint16_t)estat[i], hi = (uint16_t)(estat[i] >> 16);
		CHECK_EQ((lo ^ hi) & 0x0044u, 0x0044u, "erase status burst DQ6 and DQ2 toggle between halves");
	}
	// Suspend erase (B0): selected sector reads status (DQ7=1, DQ6 steady, DQ2 toggles),
	// other sectors read the array via the halfword path
	w16_at(0, 0x7FF000, 0xB0);
	b.raw = true;
	b.run(b.burst(false, 2 * 0x7FF000, 4, 0, "erase-suspend status burst"));
	std::vector<uint32_t> sstat = b.raw_beats;
	b.run_class(b.burst(false, 0x00001000, 4, 1, "erase-suspend other-bank array burst"), false);
	std::vector<uint32_t> sarray = b.raw_beats;
	b.raw = false;
	for (int i = 0; i < 4; i++) {
		uint16_t lo = (uint16_t)sstat[i], hi = (uint16_t)(sstat[i] >> 16);
		CHECK_EQ(lo & 0x0080u, 0x0080u, "erase-suspend DQ7=1");
		CHECK_EQ((lo ^ hi) & 0x0044u, 0x0004u, "erase-suspend DQ6 steady, DQ2 toggles");
		CHECK_EQ(sarray[i], r32_halfpath(0x00001000 + 4 * i), "erase-suspend array burst vs halfword path");
	}
	// Resume erase (30) and wait for completion
	w16_at(0, 0x7FF000, 0x30);
	while (r16_at(0, 0x7FF000) != 0xFFFF) {}

	// 3. Bursts crossing chip window boundaries:
	// 3a. CS1 -> CS2/CS3 (0x03FFFFF8, 0x03FFFFFC, 0x04000000, 0x04000004) in read-array mode
	b.raw = true;
	b.run(b.burst(false, 0x03FFFFF8u, 4, 0, "CS1 to CS2/CS3 crossing burst (read-array)"));
	std::vector<uint32_t> cross_arr = b.raw_beats;
	b.raw = false;
	CHECK_EQ(cross_arr[0], r32_halfpath(0x03FFFFF8u), "CS1->CS2 crossing beat 0 (CS1)");
	CHECK_EQ(cross_arr[1], r32_halfpath(0x03FFFFFCu), "CS1->CS2 crossing beat 1 (CS1)");
	CHECK_EQ(cross_arr[2], 0x00000000u, "CS1->CS2 crossing beat 2 (CS2 empty)");
	CHECK_EQ(cross_arr[3], 0x00000000u, "CS1->CS2 crossing beat 3 (CS2 empty)");

	// 3b. CS1 -> CS2/CS3 crossing burst while CS1 is in autoselect mode (halfword path)
	unlock_at(0x02000000u); w16_at(0x02000000u, 0x555, 0x90);
	b.raw = true;
	b.run(b.burst(false, 0x03FFFFF8u, 4, 0, "CS1 to CS2/CS3 crossing burst (autoselect)"));
	std::vector<uint32_t> cross_auto = b.raw_beats;
	b.raw = false;
	uint32_t want_auto_f8 = (uint32_t)r16_at(0x02000000u, 0x3FFFFCu) | ((uint32_t)r16_at(0x02000000u, 0x3FFFFDu) << 16);
	uint32_t want_auto_fc = (uint32_t)r16_at(0x02000000u, 0x3FFFFEu) | ((uint32_t)r16_at(0x02000000u, 0x3FFFFFu) << 16);
	CHECK_EQ(cross_auto[0], want_auto_f8, "CS1->CS2 autoselect crossing beat 0");
	CHECK_EQ(cross_auto[1], want_auto_fc, "CS1->CS2 autoselect crossing beat 1");
	CHECK_EQ(cross_auto[2], 0x00000000u, "CS1->CS2 autoselect crossing beat 2 (CS2 empty)");
	CHECK_EQ(cross_auto[3], 0x00000000u, "CS1->CS2 autoselect crossing beat 3 (CS2 empty)");
	w16_at(0x02000000u, 0, 0xF0);

	// 3c. CS0 -> CS1 (0x01FFFFF8, 0x01FFFFFC, 0x02000000, 0x02000004) in read-array mode
	b.raw = true;
	b.run(b.burst(false, 0x01FFFFF8u, 4, 0, "CS0 to CS1 crossing burst"));
	std::vector<uint32_t> cross_cs01 = b.raw_beats;
	b.raw = false;
	CHECK_EQ(cross_cs01[0], r32_halfpath(0x01FFFFF8u), "CS0->CS1 crossing beat 0 (CS0)");
	CHECK_EQ(cross_cs01[1], r32_halfpath(0x01FFFFFCu), "CS0->CS1 crossing beat 1 (CS0)");
	CHECK_EQ(cross_cs01[2], r32_halfpath(0x02000000u), "CS0->CS1 crossing beat 2 (CS1)");
	CHECK_EQ(cross_cs01[3], r32_halfpath(0x02000004u), "CS0->CS1 crossing beat 3 (CS1)");

	// Cancel halfword and word reads before and after launch.
	// Immediately request another chip so a stale ACK would corrupt it.
	for (int sel : {3, 15}) {
		for (int clocks : {1, 4, 7}) {
			settle_idle();
			b.cur = b.single(false, 0x00612340u, sel, 0, "cancel flash read");
			b.bi = 0;
			b.busy = true;
			for (int i = 0; i < clocks; i++) b.tick();
			CHECK(b.busy, "unexpected early response to flash read");
			b.busy = false;
			b.tick();
			b.run(b.single(false, 0x02012380u, 15, 0, "read after cancellation"));
		}
	}

	// NEM-4's third chip shares the bridge. Vary the launch phase after
	// each phase-aligned ACK and check the wrap from word 3 to word 0.
	settle_idle();
	b.t->nem4 = 1;
	settle_idle();
	// The original 8 MiB CS0 is mirrored in its 32 MiB window.
	// Check halfwords and lines against what the SDRAM holds.
	for (uint32_t mirror = 0; mirror < 0x02000000u; mirror += 0x00800000u) {
		const uint32_t base = mirror + 0x00030240u;
		uint32_t words[4];
		for (int i = 0; i < 4; i++) {
			const uint32_t h = 0x00030240u / 2 + 2 * i;
			words[i] = b.flash_half(0, h) | ((uint32_t)b.flash_half(0, h + 1) << 16);
			CHECK_EQ(r32_halfpath(base + 4 * i), words[i], "NEM-4 scalar CS0 mirror");
		}
		b.raw = true;
		b.run_class(b.burst(false, base + 12, 4, 1, "NEM-4 CS0 wrap"), true);
		b.raw = false;
		CHECK_EQ(b.raw_beats.size(), 4u, "NEM-4 CS0 line size");
		for (int i = 0; i < 4; i++)
			CHECK_EQ(b.raw_beats[i], words[(i + 3) & 3], "NEM-4 CS0 line mirror");
	}
	const uint32_t cs2 = 0x04020000u;
	uint32_t expected[4];
	for (int i = 0; i < 4; i++) expected[i] = r32_halfpath(cs2 + 4 * ((3 + i) & 3));
	b.raw = true;
	for (int phase = 0; phase < 3; phase++) {
		settle_idle();
		for (int i = 0; i < phase; i++) b.tick();
		uint64_t start = b.cyc;
		b.run_class(b.burst(false, cs2 + 12, 4, 1, "NEM-4 CS2 wrap"), true);
		check_fill(b.cyc - start, 23, "CS2");
		for (size_t i = 0; i < b.raw_beats.size(); i++) CHECK_EQ(b.raw_beats[i], expected[i], "CS2 vs halfword");
	}
	b.raw = false;
	settle_idle();
	b.t->nem4 = 0;
	settle_idle();

	// The mounted PMM: CS0's last 64 KB come from the overlay, on both boards,
	// for lines, words, and programming; the image's own stay as they are.
	for (int nem4 = 0; nem4 < 2; nem4++) {
		const uint32_t top = nem4 ? 0x7F0000u : 0xFF0000u;
		b.t->nem4 = nem4;
		b.t->pmm_overlay = 1;
		settle_idle();
		b.t->reset = 1; for (int i = 0; i < 4; i++) b.tick(); b.t->reset = 0;
		b.ra_live = false;
		b.run(b.burst(false, top + 0x1230u, 4, 1, "PMM overlay line"));
		b.run(b.burst(false, top + 0x1240u, 4, 1, "PMM overlay line read ahead"));
		b.run(b.burst(false, top - 0x10u, 4, 1, "the line below the PMM"));
		b.run(b.single(false, top + 0xFFFCu, 0xF, 0, "PMM overlay word"));
		b.run(b.single(false, top | 0x01000000u, 0xF, 0, "PMM overlay through a mirror"));
		const uint32_t image = sdram_physical_halfword(0x2000000u + top + 0x2468);
		const uint16_t own = b.chip.lin(image);
		const uint32_t pw = (top + 0x2468u) / 2;
		const uint16_t was = (uint16_t)b.flash_word(top + 0x2468u), now = (uint16_t)(was & 0x0FF0u);
		b.pmm_marks = b.cs1_marks = 0;
		unlock_at(0); w16_at(0, 0x555, 0xA0); w16_at(0, pw, now);
		while (((r16_at(0, pw) ^ now) & 0x80) != 0) {}
		settle_idle();
		CHECK_EQ((uint16_t)b.flash_word(top + 0x2468u), now, "word programmed in the overlay");
		CHECK_EQ(b.chip.lin(image), own, "the image's own PMM");
		CHECK_EQ(b.pmm_marks, was == now ? b.pmm_marks : 1u, "PMM marks for a programmed word");
		CHECK_EQ(b.cs1_marks, 0u, "CS1 marks for a PMM word");
		if (b.pmm_marks) CHECK_EQ(b.last_mark, 0x2468u >> 9, "the marked PMM block");
		b.run(b.burst(false, (top + 0x2468u) & ~0xFu, 4, 1, "PMM overlay line after a program"));
	}
	settle_idle();
	b.t->nem4 = 0; b.t->pmm_overlay = 0;
	b.t->reset = 1; for (int i = 0; i < 4; i++) b.tick(); b.t->reset = 0;
	b.ra_live = false;
	settle_idle();

	printf("flash 16-byte line, clocks on a quiet bus: open row %llu, row conflict %llu, read ahead %llu; a word %llu, a halfword %llu\n",
		(unsigned long long)row_hit, (unsigned long long)row_miss, (unsigned long long)ahead,
		(unsigned long long)word_clks, (unsigned long long)half_clks);
}

}  // namespace

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	uint32_t seed = 1;
	int txns = 30000;
	for (int i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "--seed") && i + 1 < argc) seed = (uint32_t)strtoul(argv[++i], nullptr, 0);
		else if (!strcmp(argv[i], "--txns") && i + 1 < argc) txns = atoi(argv[++i]);
	}
	Bench b(seed);
	for (int i = 0; i < 4; i++) b.tick();
	b.t->sdram_init = 0;
	while (!b.t->sdram_ready && b.cyc < 30000) b.tick();
	CHECK(b.t->sdram_ready, "SDRAM never ready");
	b.t->reset = 0;
	b.tick();

	// the boot code's memory-controller set-up, read back
	const uint32_t emif_init[][2] = {{0x00, 0x7037F800}, {0x04, 0xB2950489}, {0x08, 0x37}, {0x10, 0x20202112}, {0x14, 0x20202112}, {0x18, 0x01100000}};
	for (auto &e : emif_init) b.run(b.single(true, 0x08000000u + e[0], 0xF, e[1], "EMIF set-up"));
	for (auto &e : emif_init) b.run(b.single(false, 0x08000000u + e[0], 0xF, 0, "EMIF read-back"));
	// the CS2 ID probe finds nothing
	b.run(b.single(false, 0x04000000u, 0x3, 0, "CS2 manufacturer"));
	b.run(b.single(false, 0x04000002u, 0xC, 0, "CS2 device"));

	// Verify safe read-fill classification and initialize EMIF registers.
	for (uint32_t base : {0x00000000u, 0x02000000u, 0x04000000u, 0x08000000u,
							 0x0A000000u, ASIC_ROM, 0x0C004000u, 0x0C100000u, 0x10000000u})
		for (uint32_t off = 0; off < 16; off += 4)
			b.run(b.burst(false, base + off, 4, 1, "first-ACK target class"));
	for (uint32_t a = 0; a < EMIF_BYTES; a += 16) b.run(b.burst(true, 0x08000000u + a, 4, 0, "EMIF fill"));

	// Reproduce the QD upload at the same low offset as the ASIC ROM entry.
	b.run(b.single(true, 0x0C0303DCu, 0x3, 0x00008E56u, "DSP upload low halfword"));
	b.run(b.single(true, 0x0C0303DCu, 0xC, 0x18760000u, "DSP upload high halfword"));
	b.run(b.single(false, 0x0C0303DCu, 0xF, 0, "DSP upload combines both halfwords"));
	const uint32_t ram_words[][2] = {
		{0x0C004748u, 0x12345678u},
		{0x0C00FF00u, 0x89ABCDEFu}, {0x0C03FF00u, 0x76543210u},
		{0x0C06FF00u, 0x11223344u}, {0x0A06FF00u, 0xA5A5A5A5u},
	};
	for (const auto &word : ram_words)
		b.run(b.single(true, word[0], 0xF, word[1], "write separate RAM windows"));
	b.run(b.single(false, ASIC_ROM + 0x3DC, 0xC, 0, "ASIC Thumb entry survives the DSP upload"));
	b.run(b.single(true, ASIC_ROM + 0x3DC, 0xC, 0, "ASIC ROM rejects a write"));
	b.run(b.burst(false, ASIC_ROM + 0x3DC, 4, 1, "ASIC ROM cache line after rejected write"));
	b.run(b.burst(false, ASIC_ROM + 0xFF8, 4, 0, "linear read crosses from ASIC ROM to SDRAM"));
	for (const auto &word : ram_words)
		b.run(b.single(false, word[0], 0xF, 0, "read separate RAM windows"));
	CHECK_EQ(b.chip.lin(sdram_physical_halfword(ONCHIP_BACKING + 0x03FF00)), 0x3210, "DSP upload is in SDRAM");
	CHECK_EQ(b.chip.lin(sdram_physical_halfword(ONCHIP_BACKING + 0x06FF00)), 0x3344, "auxiliary upload is in SDRAM");
	CHECK_EQ(b.chip.lin(sdram_physical_halfword(ONCHIP_BACKING + 0x004748)), 0x5678, "communication RAM is in SDRAM");

	// latencies on a quiet bus
	b.lat_prefix = "quiet ";
	auto quiet = [&](Txn x) { for (int i = 0; i < 40; i++) b.tick(); b.run(x); };
	quiet(b.single(false, 0x0A001000, 0xF, 0, "single read"));
	quiet(b.burst(false, 0x0A002000, 4, 0, "line fill"));
	quiet(b.single(false, 0x0C004100, 0xF, 0, "single read"));
	quiet(b.burst(false, 0x0C004200, 4, 0, "line fill"));
	quiet(b.burst(false, 0x00010000, 4, 0, "line fill"));
	quiet(b.burst(false, 0x00010010, 4, 0, "line fill"));
	b.lat_prefix = "";

	masked_write_bursts(b);
	read_ahead(b);
	b.fills = b.fills_ahead = 0;
	for (int i = 0; i < txns && sim::failures() < 20; i++) b.random_txn();
	read_ahead(b);

	device_contention(b);
	restart_mid_read(b);
	flash_commands(b);
	flash_line_bursts(b);
	for (int i = 0; i < 2000 && sim::failures() < 20; i++) b.random_txn();

	for (int i = 0; i < 100; i++) b.tick();
	CHECK_EQ(b.unmapped_pulses, b.unmapped_txn_beats, "unmapped pulses");
	if (b.chip.errors) sim::fail("the SDRAM chip model reported %d error(s)", b.chip.errors);

	printf("%llu beats acked, %llu peripheral accesses, %llu clocks\n", (unsigned long long)b.acks,
		(unsigned long long)b.p_accesses, (unsigned long long)b.cyc);
	printf("SDRAM line fills in the random traffic: %llu, %llu of them from the read-ahead line\n",
		(unsigned long long)b.fills, (unsigned long long)b.fills_ahead);
	CHECK(b.fills_ahead > 50, "the random traffic hardly used the read-ahead line");
	printf("clocks from a beat on the bus to its ack (min / mean / max):\n");
	for (auto &kv : b.lat)
		printf("  %-26s %6llu x  %3llu / %5.1f / %llu\n", kv.first.c_str(), (unsigned long long)kv.second.n,
			(unsigned long long)kv.second.min, (double)kv.second.sum / kv.second.n, (unsigned long long)kv.second.max);
	return sim::finish("ngage_mem");
}
