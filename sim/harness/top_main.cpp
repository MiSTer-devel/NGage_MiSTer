// Bench for the whole core (module emu of NGage.sv): the shell with the board
// devices, stand-ins for hps_io and video_mixer (sim/stubs), and a model of
// the DDRAM port.
//
//   Vemu [--out DIR] [--firmware-only]
//
//  * with no firmware the panel sleeps and the outputs show a black 176x208
//    frame;
//  * held joystick buttons and keyboard keys reach the key vector at their
//    matrix positions;
//  * flash images loaded through ioctl land in DDR3 at 0x31000000 (CS0) and
//    0x32000000 (CS1), byte for byte, with the port busy at random;
//  * the CPU waits for both images and the RTC (or its timeout), then runs the small
//    program at the start of the CS0 image (a store to SDRAM, a load back, a
//    second store);
//  * mounting an MMC image makes the card read its last block (the sidecar);
//  * one OSD opening writes both mounted flash images through the shared
//    DDR port, with no repeated saves while the menu stays open;
//  * a second program wakes the panel and draws a picture through the UPP's
//    LCD interface as the firmware does (MADCTL 0xD4, 12-bit pixels): it
//    comes out of the MiSTer video outputs upright, against the picture built
//    here from the same formula; the first frame is the boot milestone;
//  * rotation turns the frame and the aspect ratio with it; the aspect, scale
//    and vertical crop options go through video_freak;
//  * the SDRAM chip model on the SDRAM pins and the DDRAM port model behind
//    DDR3 see no timing or protocol error.
// Frames go to DIR as PPM.
#include "Vemu.h"
#include "Vemu___024root.h"
#include "verilated.h"
#include "common.h"
#include "ddram_model.h"
#include "sdram_model.h"
#include <algorithm>
#include <cstring>
#include <utility>
#include <vector>
#include <string>

namespace {

constexpr int W = 176, H = 208;

// the picture the bench's LCD program draws (lcd_prog in main), 12 bpp
uint16_t pattern(int x, int y) {
	return (uint16_t)((x & 15) << 8 | (y & 15) << 4 | (((x >> 4) + (y >> 4)) & 15));
}
// 12 bpp through the panel's reset RGBSET table
uint16_t to565(uint16_t p) {
	auto l5 = [](int v) { return v == 15 ? 31 : v * 2; };
	auto l6 = [](int v) { return v == 15 ? 63 : v * 4; };
	return (uint16_t)(l5(p >> 8) << 11 | l6((p >> 4) & 15) << 5 | l5(p & 15));
}

struct Bench {
	Vemu *t = new Vemu;
	Vemu___024root *r;
	sim::Rng rng{11};
	uint64_t clocks = 0;
	// DDR3, 0x31000000 to 0x327FFFFF
	static constexpr uint32_t DDR_BASE = 0x31000000u, DDR_SIZE = 0x01800000u;
	DdramModel dm{51u << 20, 5};
	uint8_t *ddr;                    // the flash windows in dm
	uint64_t ddr_writes = 0, debug_writes = 0;
	bool ddr_stray = false;
	SdramChip chip{9};
	// OSD info messages
	std::vector<int> infos;
	bool info_prev = false;
	// MMC image served on SD slot 0
	std::vector<uint8_t> img;
	int sd_state = 0, sd_delay = 0, sd_word = 0, sd_words = 0;
	std::vector<uint32_t> sd_lbas;
	// slot 1: the CS1 save file
	std::vector<uint8_t> img1, img2;
	bool serving_pmm = false, s1_write = false;
	uint64_t pmm_reads = 0;
	int s1_state = 0, s1_delay = 0, s1_word = 0, s1_words = 0;
	uint32_t s1_lba = 0;
	uint64_t s1_reads = 0, s1_writes = 0;
	bool disk_led = false;
	// writes the CPU makes on the Wishbone port (address, data)
	std::vector<std::pair<uint32_t, uint32_t>> cpu_writes;

	Bench() : r(t->rootp) {
		ddr = &dm.mem[DDR_BASE - DdramModel::BASE];
		memset(ddr, 0x5A, DDR_SIZE);
		dm.prof.busy_pct = 25;
		t->CLK_50M = 0; t->RESET = 1; t->DDRAM_BUSY = 0; t->DDRAM_DOUT = 0; t->DDRAM_DOUT_READY = 0;
		t->HDMI_WIDTH = 0; t->HDMI_HEIGHT = 0; t->OSD_STATUS = 0; t->SD_MISO = 1; t->SD_CD = 1;
		t->UART_CTS = 0; t->UART_RXD = 1; t->UART_DSR = 0; t->USER_IN = 0x7F; t->CLK_AUDIO = 0;
		t->eval();
		for (int i = 0; i < 8; i++) tick();
		t->RESET = 0;
	}
	~Bench() { t->final(); delete t; }

	void download(int index, const std::vector<uint8_t> &data, bool complete = true, uint32_t bytes = 0, uint32_t offset = 0) {
		auto &h = *r;
		h.emu__DOT__hps_io__DOT__sim_index = index;
		h.emu__DOT__hps_io__DOT__sim_download = 1;
		ticks(5);
		auto wait = [&]() {
			uint64_t end = clocks + 10000000;
			while (h.emu__DOT__hps_io__DOT__sim_wait && clocks < end) tick();
			CHECK(clocks < end, "download backpressure timeout");
		};
		for (size_t a = 0; a < data.size(); a += 2) {
			wait();
			h.emu__DOT__hps_io__DOT__sim_addr = offset + (uint32_t)a;
			h.emu__DOT__hps_io__DOT__sim_dout = data[a] | ((a + 1 < data.size() ? data[a + 1] : 0x7A) << 8);
			h.emu__DOT__hps_io__DOT__sim_wr = 1;
			tick(); h.emu__DOT__hps_io__DOT__sim_wr = 0;
			ticks(rng.range(1, 6));
		}
		// Synthetic programs occupy the first page; exercise the complete
		// upload handshake with a final word at the physical array end.
		// Indexes 0x00 and 0x40 are boot0.rom and boot1.rom: CS0 and CS1.
		bool is_cs0 = index == 3 || index == 0x00, is_cs1 = index == 4 || index == 0x40;
		if (complete && (is_cs0 || is_cs1)) {
			wait();
			h.emu__DOT__hps_io__DOT__sim_addr = (bytes ? bytes : (is_cs0 ? 16u << 20 : 8u << 20)) - 2;
			h.emu__DOT__hps_io__DOT__sim_dout = 0x5a5a;
			h.emu__DOT__hps_io__DOT__sim_wr = 1;
			tick();
			h.emu__DOT__hps_io__DOT__sim_wr = 0;
		}
		wait(); ticks(5);
		h.emu__DOT__hps_io__DOT__sim_download = 0;
		ticks(5);

	}

	// The two save slots share one HPS buffer with the MMC.
	void s1_step() {
		auto &h = *r;
		bool c = h.emu__DOT__hps_io__DOT__sim_sd_rd1 || h.emu__DOT__hps_io__DOT__sim_sd_wr1;
		bool pm = h.emu__DOT__hps_io__DOT__sim_sd_rd2 || h.emu__DOT__hps_io__DOT__sim_sd_wr2;
		switch (s1_state) {
		case 0:
			if ((c || pm) && sd_state == 0) {
				serving_pmm = !c;
				s1_write = serving_pmm ? h.emu__DOT__hps_io__DOT__sim_sd_wr2 : h.emu__DOT__hps_io__DOT__sim_sd_wr1;
				s1_lba = serving_pmm ? h.emu__DOT__hps_io__DOT__sim_sd_lba2 : h.emu__DOT__hps_io__DOT__sim_sd_lba1;
				int count = serving_pmm ? h.emu__DOT__hps_io__DOT__sim_sd_blk_cnt2 : h.emu__DOT__hps_io__DOT__sim_sd_blk_cnt1;
				CHECK(count == 7 && !(s1_lba & 7), "aligned 4 KiB flash transfer");
				s1_words = 256 * (count + 1);
				s1_delay = 40;
				s1_state = 1;
			}
			break;
		case 1:
			if (--s1_delay == 0) {
				h.emu__DOT__hps_io__DOT__sim_sd_addr = 0;
				h.emu__DOT__hps_io__DOT__sim_sd_ack = serving_pmm ? 4 : 2;
				s1_word = 0; s1_delay = 3; s1_state = 2;
			}
			break;
		case 2:
			if (--s1_delay > 0) break;
			s1_delay = 3;
			if (s1_word < s1_words) {
				size_t off = (size_t)s1_lba * 512 + s1_word * 2;
				auto &image = serving_pmm ? img2 : img1;
				if (s1_write) {
					uint16_t word = serving_pmm ? h.emu__DOT__hps_io__DOT__sim_sd_din2 : h.emu__DOT__hps_io__DOT__sim_sd_din1;
					image.at(off) = (uint8_t)word;
					image.at(off + 1) = (uint8_t)(word >> 8);
					h.emu__DOT__hps_io__DOT__sim_sd_addr = s1_word + 1;
				} else {
					h.emu__DOT__hps_io__DOT__sim_sd_addr = s1_word;
					h.emu__DOT__hps_io__DOT__sim_sd_dout = (uint16_t)(image.at(off) | image.at(off + 1) << 8);
					h.emu__DOT__hps_io__DOT__sim_sd_wr_buf = 1;
				}
				s1_word++;
			} else {
				h.emu__DOT__hps_io__DOT__sim_sd_ack = 0;
				if (s1_write) ++s1_writes;
				else if (serving_pmm) ++pmm_reads;
				else ++s1_reads;
				s1_state = 0;
			}
			break;
		}
	}

	void sd_step() {
		r->emu__DOT__hps_io__DOT__sim_sd_wr_buf = 0;
		r->emu__DOT__hps_io__DOT__sim_mounted = 0;
		if (s1_state) { s1_step(); return; }
		s1_step();
		if (s1_state) return;
		switch (sd_state) {
		case 0:
			if (r->emu__DOT__hps_io__DOT__sim_sd_rd) {
				sd_lbas.push_back(r->emu__DOT__hps_io__DOT__sim_sd_lba);
				sd_words = 256 * (r->emu__DOT__hps_io__DOT__sim_sd_blk_cnt + 1);
				sd_delay = 100;
				sd_state = 1;
			}
			break;
		case 1:
			if (--sd_delay == 0) { r->emu__DOT__hps_io__DOT__sim_sd_ack = 1; sd_word = 0; sd_delay = 4; sd_state = 2; }
			break;
		case 2:
			if (--sd_delay > 0) break;
			sd_delay = 4;
			if (sd_word < sd_words) {
				size_t off = (size_t)sd_lbas.back() * 512 + sd_word * 2;
				r->emu__DOT__hps_io__DOT__sim_sd_addr = sd_word;
				r->emu__DOT__hps_io__DOT__sim_sd_dout = off + 1 < img.size() ? (uint16_t)(img[off] | img[off + 1] << 8) : 0;
				r->emu__DOT__hps_io__DOT__sim_sd_wr_buf = 1;
				sd_word++;
			} else {
				r->emu__DOT__hps_io__DOT__sim_sd_ack = 0;
				sd_state = 0;
			}
			break;
		}
	}

	void tick() {
		t->DDRAM_BUSY = dm.busy;
		t->DDRAM_DOUT = dm.dout;
		t->DDRAM_DOUT_READY = dm.dout_ready;
		t->SDRAM_DQ = chip.sample(clocks + 1);
		t->eval();
		// the DDRAM port takes a write at an edge where WE is high and BUSY low
		// (registers start at 0 on the FPGA, at random here: skip the reset)
		if (clocks >= 8) {
			if (t->DDRAM_WE && !t->DDRAM_BUSY) {
				uint64_t byte = (uint64_t)t->DDRAM_ADDR << 3;
				for (int i = 0; i < 8; i++) {
					if (!(t->DDRAM_BE >> i & 1)) continue;
					uint64_t a = byte + i;
					if (a >= 0x331F0000u && a < 0x33200000u) continue;
					if ((a < DDR_BASE || a >= 0x33100000u) && // flash and exception trace
					    (a < 0x33200000u || a >= 0x33210000u)) ddr_stray = true;
				}
				if (byte >= 0x331F0000u && byte < 0x33200000u) debug_writes++;
				else ddr_writes++;
			}
			dm.step(t->DDRAM_RD, t->DDRAM_WE, t->DDRAM_ADDR, t->DDRAM_BURSTCNT, t->DDRAM_DIN, t->DDRAM_BE);
		}
		t->CLK_50M = 1; t->eval();
		clocks++;
		SdramPins p;
		p.cs_n = t->SDRAM_nCS; p.ras_n = t->SDRAM_nRAS; p.cas_n = t->SDRAM_nCAS; p.we_n = t->SDRAM_nWE;
		p.ba = t->SDRAM_BA; p.a = t->SDRAM_A; p.dqm = t->SDRAM_DQML | t->SDRAM_DQMH << 1;
		p.dq_oe = t->SDRAM_DQ__en != 0; p.dq_o = t->SDRAM_DQ__out;
		if (!t->SDRAM_CKE) sim::fail("SDRAM CKE low");
		if (clocks > 2) chip.edge(clocks, p);
		bool ir = r->emu__DOT__hps_io__DOT__sim_info_req;
		if (ir && !info_prev) infos.push_back(r->emu__DOT__hps_io__DOT__sim_info);
		info_prev = ir;
		if (t->LED_DISK & 1) disk_led = true;
		if (r->emu__DOT__wb_cyc && r->emu__DOT__wb_we && r->emu__DOT__wb_ack)
			cpu_writes.emplace_back(r->emu__DOT__wb_adr, r->emu__DOT__wb_dat_w);
		sd_step();
		t->CLK_50M = 0; t->eval();
	}
	void ticks(uint64_t n) { while (n--) tick(); }

	// the next whole frame as the outputs show it: the pixels under DE
	sim::Image frame() {
		bool vs_prev = t->VGA_VS;
		// to the start of a frame
		for (;;) { tick(); if (t->VGA_VS && !vs_prev) break; vs_prev = t->VGA_VS; }
		std::vector<std::vector<uint32_t>> rows;
		std::vector<uint32_t> row;
		bool de_prev = false;
		vs_prev = true;
		for (;;) {
			tick();
			if (t->VGA_VS && !vs_prev) break;
			vs_prev = t->VGA_VS;
			if (!t->CE_PIXEL) continue;
			if (t->VGA_DE) row.push_back((uint32_t)t->VGA_R << 16 | (uint32_t)t->VGA_G << 8 | t->VGA_B);
			else if (de_prev) { rows.push_back(row); row.clear(); }
			de_prev = t->VGA_DE;
		}
		int h = (int)rows.size(), w = h ? (int)rows[0].size() : 0;
		sim::Image im(w, h);
		for (int y = 0; y < h; y++) {
			if ((int)rows[y].size() != w) sim::fail("frame line %d has %zu pixels, line 0 %d", y, rows[y].size(), w);
			for (int x = 0; x < w && x < (int)rows[y].size(); x++)
				im.set(x, y, (uint8_t)(rows[y][x] >> 16), (uint8_t)(rows[y][x] >> 8), (uint8_t)rows[y][x]);
		}
		return im;
	}
};

// compare a captured frame with the picture, turned by rot
int compare(const sim::Image &got, int rot, const char *what) {
	bool turned = rot == 1 || rot == 2;
	int w = turned ? H : W, h = turned ? W : H;
	if (got.w != w || got.h != h) { sim::fail("%s: frame is %dx%d, want %dx%d", what, got.w, got.h, w, h); return -1; }
	int bad = 0;
	for (int y = 0; y < h; y++)
		for (int x = 0; x < w; x++) {
			int sx = x, sy = y;
			if (rot == 1) { sx = y; sy = H - 1 - x; }
			if (rot == 2) { sx = W - 1 - y; sy = x; }
			uint32_t want = sim::rgb565_to_888(to565(pattern(sx, sy)));
			if (got.get(x, y) != want && bad++ < 4)
				sim::fail("%s: pixel (%d,%d) = %06x, want %06x", what, x, y, got.get(x, y), want);
		}
	if (bad > 4) sim::fail("%s: %d pixels differ", what, bad);
	return bad;
}

// a whole upright frame with every pixel black
bool dark(const sim::Image &got) {
	if (got.w != W || got.h != H) return false;
	for (int y = 0; y < H; y++)
		for (int x = 0; x < W; x++)
			if (got.get(x, y)) return false;
	return true;
}

}  // namespace

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	std::string out = "sim/build/out";
	bool firmware_only = false;
#ifdef NGAGE_DEBUG
	constexpr bool debugger = true;
#else
	constexpr bool debugger = false;
#endif
	for (int i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "--out") && i + 1 < argc) out = argv[++i];
		else if (!strcmp(argv[i], "--firmware-only")) firmware_only = true;
	}
	Bench b;
	auto &R = *b.r;

	// no firmware: the panel sleeps and the picture is black
	sim::Image f;
	if (!firmware_only) {
		b.frame();
		f = b.frame();
		CHECK(dark(f), "the picture with no firmware");
		CHECK_EQ(b.t->VIDEO_ARX, W, "aspect X");
		CHECK_EQ(b.t->VIDEO_ARY, H, "aspect Y");
	} else b.ticks(20000);
	CHECK(!b.t->LED_USER, "LED_USER on with the panel dark");

	// keys: Up and 5 on the joystick, Call (A) and Power (P) on the keyboard,
	// at their places in the key vector (rtl/board/ngage_keys.sv: K_UP 0,
	// K_CALL 15, K_5 17; the power key is not in the matrix)
	R.emu__DOT__hps_io__DOT__sim_joy0 = 1u << 3 | 1u << 4;
	auto key = [&](int code, bool down) {
		uint16_t k = R.emu__DOT__hps_io__DOT__sim_ps2_key;
		R.emu__DOT__hps_io__DOT__sim_ps2_key = (uint16_t)((~k & 0x400) | (down ? 0x200 : 0) | code);
		b.ticks(10);
	};
	key(0x1C, true);
	key(0x4D, true);
	b.ticks(1000);
	CHECK_EQ(R.emu__DOT__keys, 1u << 0 | 1u << 15 | 1u << 17, "keys held: Up, Call and 5");
	CHECK(R.emu__DOT__power_key, "the power key held");
	R.emu__DOT__hps_io__DOT__sim_joy0 = 0;
	key(0x1C, false);
	key(0x4D, false);
	b.ticks(1000);
	CHECK_EQ(R.emu__DOT__keys, 0, "keys released");
	CHECK(!R.emu__DOT__power_key, "the power key released");

	// PS/2 set 2. Bit 8 distinguishes Home from keypad 7.
	const std::pair<int, int> keyboard[] = {
		{0x54, 10}, {0x5B, 2}, {0x1C, 15}, {0x1B, 7}, // [, ], A, S
		{0x5A, 9}, {0x16C, 4},                        // Enter, Home
		{0x0E, 19}, {0x55, 19}, {0x14A, 19},          // backtick, =, keypad /
		{0x1A, 17}, {0x22, 18},                       // Z, X
		{0x2E, 17}, {0x3D, 18}, {0x73, 17}, {0x6C, 18} // 5, 7 on both the number row and keypad
	};
	for (auto [code, bit] : keyboard) {
		key(code, true);
		CHECK(R.emu__DOT__keys == (1u << bit) && !R.emu__DOT__power_key, "wrong key for PS/2 %03x", code);
		key(code, false);
		CHECK(!R.emu__DOT__keys && !R.emu__DOT__power_key, "stuck key for PS/2 %03x", code);
	}
	// Leave F1 through F12 to MiSTer.
	for (int code : {0x05, 0x06, 0x04, 0x0C, 0x03, 0x0B, 0x83, 0x0A, 0x01, 0x09, 0x78, 0x07}) {
		key(code, true);
		CHECK(!R.emu__DOT__keys && !R.emu__DOT__power_key, "function key reached phone: PS/2 %02x", code);
		key(code, false);
	}

	// every joystick input on its own, in the order of CONF_STR's J line
	// (the digits other than 5 and 7 come after Power, which is not in the
	// matrix), at its key's place in the vector
	static const int joy_key[25] = {
		6, 1, 5, 0,                                // right, left, down, up
		17, 18, 9, 10, 2, 4, 15, 7, 27, 19, 3, 8,  // 5 7 OK LSK RSK Menu Call End * # Clear Edit
		-1,                                        // Power
		23, 12, 28, 24, 29, 13, 14, 22             // 0 1 2 3 4 6 8 9
	};
	for (int i = 0; i < 25; i++) {
		R.emu__DOT__hps_io__DOT__sim_joy0 = 1u << i;
		b.ticks(20);
		CHECK_EQ(R.emu__DOT__keys, joy_key[i] < 0 ? 0u : 1u << joy_key[i], "the key of one joystick input");
		CHECK_EQ((int)R.emu__DOT__power_key, i == 16, "the power key of one joystick input");
	}
	R.emu__DOT__hps_io__DOT__sim_joy0 = 0;
	b.ticks(20);
	CHECK_EQ(R.emu__DOT__keys, 0, "keys released after the joystick walk");
	printf("keys: joystick and keyboard reach the key vector\n");

	CHECK_EQ(b.debug_writes, debugger ? 2u : 0u, "DDR debugger header writes");
	if (debugger)
		CHECK(!memcmp(&b.dm.byte(0x331F0000u), "NGT3", 4), "DDR debugger session header");

	// The two flash images load through the menu's F3 and F4 or, as here, as
	// the boot files MiSTer sends when the core starts (boot0.rom, boot1.rom:
	// no menu index, the file's number in bits 7:6). Nothing else loads flash.
	auto download = [&](int index, const std::vector<uint8_t> &data) { b.download(index, data); };
	std::vector<uint8_t> cs0(65536), cs1(32768);
	for (size_t i = 0; i < cs0.size(); i++) cs0[i] = (uint8_t)(i * 13 + (i >> 8));
	for (size_t i = 0; i < cs1.size(); i++) cs1[i] = (uint8_t)(i * 7 ^ 0xA5);
	// the CPU's program at the reset address:
	//   mov r0, #0x0A000000; ldr r1, =0x12345678; str r1, [r0]; ldr r2, [r0];
	//   add r2, r2, #1; str r2, [r0, #4]; b .
	static const uint32_t prog[] = {0xE3A0040A, 0xE59F1010, 0xE5801000, 0xE5902000,
	                                0xE2822001, 0xE5802004, 0xEAFFFFFE, 0x12345678};
	memcpy(cs0.data(), prog, sizeof prog);
	CHECK(R.emu__DOT__cpu_reset, "the CPU out of reset with no flash image");
	CHECK(!(R.emu__DOT__hps_io__DOT__sim_menumask & 2), "MGL file slots visible before upload");
	for (int index : {1, 2, 0x80, 0xC0}) b.download(index, {0x11, 0x22}, false);
	CHECK_EQ(b.ddr_writes, 0u, "the former service-file indexes, boot2.rom and boot3.rom do not write DDR");
	CHECK(R.emu__DOT__cpu_reset, "those downloads do not release reset");
	CHECK(b.infos.empty(), "a notice for a download the core does not take");
	// a file of another size as boot0.rom (the firmware file of earlier
	// cores, say): refused with the notice, nothing loaded
	b.download(0x00, std::vector<uint8_t>(4096, 0x33), false);
	b.ticks(20);
	CHECK(R.emu__DOT__cpu_reset, "a boot0.rom of the wrong size must hold reset");
	CHECK(b.infos == std::vector<int>{5}, "the notice for a boot0.rom of the wrong size");
	b.infos.clear();
	b.ddr_writes = 0;
	b.download(3, {}, false);
	b.ticks(20);
	CHECK(R.emu__DOT__cpu_reset, "incomplete flash upload must hold reset");
	CHECK(b.infos == std::vector<int>{5}, "invalid flash size notice");
	b.infos.clear();
	download(0x00, cs0);                 // boot0.rom
	b.ticks(1000);
	CHECK(R.emu__DOT__cpu_reset, "the CPU out of reset with only CS0 loaded");
	CHECK(b.cpu_writes.empty(), "CPU writes before CS1 is loaded");
	download(0x40, cs1);                 // boot1.rom
	CHECK(R.emu__DOT__hps_io__DOT__sim_menumask & 2, "MGL shortcuts hidden after both ROMs load");
	CHECK(memcmp(&b.ddr[0], cs0.data(), cs0.size()) == 0, "CS0 image in DDR3 at 0x31000000");
	CHECK(memcmp(&b.ddr[0x01000000], cs1.data(), cs1.size()) == 0, "CS1 image in DDR3 at 0x32000000");
	CHECK_EQ(b.ddr[cs0.size()], 0x5A, "byte after the CS0 image");
	CHECK_EQ(b.ddr[0x01000000 + cs1.size()], 0x5A, "byte after the CS1 image");
	CHECK(!b.ddr_stray, "DDR3 write outside the flash windows");
	CHECK_EQ(b.ddr_writes, (cs0.size() + cs1.size()) / 2 + 2, "DDR3 writes");
	printf("flash images: %llu DDR3 writes\n", (unsigned long long)b.ddr_writes);
	// No RTC transfer yet. The bench shortens the three-second timeout
	// to 256 clocks. download() already waited a few clocks after upload.
	b.ticks(240);
	CHECK(R.emu__DOT__cpu_reset, "CPU started without a clock before the RTC timeout");
	b.ticks(24);
	CHECK(!R.emu__DOT__cpu_reset, "no RTC transfer must not block boot forever");

	// Restart and send 2004-06-01 12:00:00 during the wait. Writing the
	// date bytes alone must not release the CPU before the HPS toggle.
	R.emu__DOT__hps_io__DOT__sim_status[0] = 1;
	b.ticks(8);
	R.emu__DOT__hps_io__DOT__sim_status[0] = 0;
	b.ticks(64);
	R.emu__DOT__hps_io__DOT__sim_rtc[0] = 0x01120000u;   // day 1, 12:00:00
	R.emu__DOT__hps_io__DOT__sim_rtc[1] = 0x00000406u;   // year 04, month 06
	b.ticks(4);
	CHECK(R.emu__DOT__cpu_reset, "CPU started before the RTC transfer completed");
	R.emu__DOT__hps_io__DOT__sim_rtc[2] = 1;             // bit 64: the time is sent
	b.ticks(8);
	CHECK(!R.emu__DOT__cpu_reset, "CPU waited for timeout after the RTC arrived");

	// both images in: the CPU runs its program from CS0
	{
		uint64_t t1 = b.clocks;
		while (b.cpu_writes.size() < 2 && b.clocks < t1 + 200000) b.tick();
		CHECK(!R.emu__DOT__cpu_reset, "the CPU still in reset with both images loaded");
		CHECK_EQ(b.cpu_writes.size(), 2, "CPU writes");
		if (b.cpu_writes.size() >= 2) {
			CHECK(b.cpu_writes[0] == std::make_pair(0x0A000000u, 0x12345678u), "the CPU's first store");
			CHECK(b.cpu_writes[1] == std::make_pair(0x0A000004u, 0x12345679u), "the CPU's store of the value read back");
			printf("CPU: program ran, stores %llu clocks after startup\n", (unsigned long long)(b.clocks - t1));
		}
	}
	// this program does not touch the display: the picture stays dark. A
	// start that went well puts no message on the screen
	if (!firmware_only) {
		b.frame();
		CHECK(dark(b.frame()), "the picture after loading flash");
	}
	CHECK(b.infos.empty(), "a message on a start that went well");

	auto bt_action = [&](int bit) {
		R.emu__DOT__hps_io__DOT__sim_status[0] = 1u << bit;
		b.ticks(4);
		R.emu__DOT__hps_io__DOT__sim_status[0] = 0;
		b.ticks(8);
	};
	auto bt_mask = [&]() { return R.emu__DOT__hps_io__DOT__sim_menumask & 12; };
	CHECK(!bt_mask() && b.t->UART_DTR, "QD starts offline with Host and Join available");
	bt_action(18);
	CHECK(bt_mask() == 12 && !b.t->UART_DTR && !b.t->UART_RTS, "Host claims the UART");
	bt_action(20);
	CHECK(!bt_mask() && b.t->UART_DTR && !R.emu__DOT__cpu_reset, "cancel without reboot");
	bt_action(19);
	constexpr int bit_clocks = (104000000 + 115200) / 230400;
	b.ticks(11 * bit_clocks);
	for (int byte : {0xf1, 0xf2}) {
		for (int i = 0; i < 10; ++i) {
			b.t->UART_RXD = ((0x200 | byte << 1) >> i) & 1;
			b.ticks(bit_clocks);
		}
	}
	CHECK(R.emu__DOT__cpu_reset && !b.t->UART_DTR, "Join resets with DTR asserted");
	b.ticks(160000);
	CHECK(bt_mask() == 12 && !b.t->UART_RTS && !R.emu__DOT__cpu_reset, "only Disconnect enabled");
	b.t->UART_DSR = 1; b.ticks(20);
	CHECK(b.infos == std::vector<int>{7} && !R.emu__DOT__cpu_reset, "loss reports once without reboot");
	b.infos.clear();
	bt_action(20);
	CHECK(R.emu__DOT__cpu_reset && b.t->UART_DTR, "Disconnect resets and releases DTR");
	b.ticks(160000);
	CHECK(!bt_mask() && b.t->UART_RTS && !R.emu__DOT__cpu_reset, "offline after disconnect");

	// an MMC image: the card reads its sidecar block
	b.img.assign(4096 * 512 + 512, 0x11);
	memcpy(&b.img[4096 * 512], "NGAGEMMC", 8);
	R.emu__DOT__hps_io__DOT__sim_size = b.img.size();
	// Main can still announce boot2.vhd and boot3.vhd. Neither is a device.
	for (int slot : {2, 3}) {
		R.emu__DOT__hps_io__DOT__sim_mounted = 1u << (slot + 1);
		b.ticks(20000);
		CHECK(b.sd_lbas.empty() && b.infos.empty(), "unused image slot ignored");
	}
	R.emu__DOT__hps_io__DOT__sim_mounted = 1;
	b.ticks(20000);
	CHECK_EQ(b.sd_lbas.size(), 1, "SD reads after mounting");
	if (!b.sd_lbas.empty()) CHECK_EQ(b.sd_lbas[0], 4096, "SD block read on mounting (the sidecar)");
	CHECK(b.disk_led, "LED_DISK never lit");

	// the CS1 save file on slot 1: copied into DDR3 at 0x32000000 while the
	// board is held, with no message; nothing changes it here, so nothing goes back
	{
		b.img1.resize(8u << 20);
		uint32_t x = 99;
		for (auto &c : b.img1) { x = x * 1664525u + 1013904223u; c = (uint8_t)(x >> 24); }
		b.infos.clear();
		b.disk_led = false;
		R.emu__DOT__hps_io__DOT__sim_size = b.img1.size();
		R.emu__DOT__hps_io__DOT__sim_readonly = 0;
		R.emu__DOT__hps_io__DOT__sim_mounted = 2;
		uint64_t t1 = b.clocks;
		b.ticks(100);
		CHECK(R.emu__DOT__fs_loading, "the board held while the CS1 save loads");
		while (R.emu__DOT__fs_loading && b.clocks < t1 + 30000000) b.tick();
		CHECK(!R.emu__DOT__fs_loading, "the CS1 save loaded");
		printf("CS1 save: loaded in %llu clocks, %llu requests\n", (unsigned long long)(b.clocks - t1), (unsigned long long)b.s1_reads);
		CHECK_EQ(b.s1_reads, 1024, "4 KB requests for upper 4 MB of legacy save");
		CHECK(memcmp(&b.ddr[0x01400000], b.img1.data() + (4u << 20), 4u << 20) == 0, "C: save image in DDR3 at 0x32400000");
		CHECK(memcmp(&b.ddr[0x01000000], cs1.data(), cs1.size()) == 0, "save did not overwrite CS1 firmware");
		b.ticks(20);
		CHECK(b.infos.empty(), "a message for a C: save that mounted, or for the start after it");
		CHECK(b.disk_led, "LED_DISK while the save loads");
		// Manual save with nothing changed leaves the file and screen alone.
		R.emu__DOT__hps_io__DOT__sim_status[0] = 1u << 7;
		b.ticks(200);
		R.emu__DOT__hps_io__DOT__sim_status[0] = 0;
		b.ticks(200);
		CHECK(b.infos.empty(), "no message for a clean manual save");
		CHECK_EQ(b.s1_writes, 0, "no write-back with nothing changed");
	}

	// PMM occupies the last 64 KiB of CS0. A subsequent ROM reload must
	// preserve both mounted save windows, including their final words.
	b.img2.resize(64u << 10, 0x3c);
	R.emu__DOT__hps_io__DOT__sim_size = b.img2.size();
	R.emu__DOT__hps_io__DOT__sim_mounted = 4;
	b.ticks(30);
	CHECK(R.emu__DOT__pm_loading, "PMM restore holds the board");
	uint64_t pmm_deadline = b.clocks + 500000;
	while (R.emu__DOT__pm_loading && b.clocks < pmm_deadline) b.tick();
	CHECK(!R.emu__DOT__pm_loading, "PMM restore completed");
	CHECK_EQ(b.pmm_reads, 16, "PMM reads from slot 2");
	CHECK(memcmp(&b.ddr[0x02200000], b.img2.data(), b.img2.size()) == 0, "PMM mounted in its shared DDR window");

	// The phone's date (rtl/mister/pmm_date.sv): a PMM with the two date
	// records has MiSTer's date in both before the CPU starts again; the
	// record after them and the file are left as they were.
	const auto check_date = [&](bool nem4) {
		const auto writes_before = b.s1_writes;
		const std::vector<uint8_t> plain = b.img2;
		std::vector<uint8_t> pm(64u << 10, 0xFF);
		static const uint8_t head[] = {0xF0, 0xF0, 0xF8, 0xFF, 0x02, 0x00, 'P', 'M', 'M', 'C', 'A', 'T', 1, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 2, 0};
		// The last NEM-4 sector starts at 0xC000. Put the dates beyond its
		// midpoint so the QD walk could never reach them.
		const size_t base = nem4 ? 0xC000 : 0;
		const size_t first = nem4 ? 0x2100 : 0x20;
		memcpy(&pm[base], head, sizeof head);
		if (nem4) {
			const uint8_t link[12] = {0xF4, 10, 0, 0, 0x55, 0xFF, 0xFF, 0xFF, 0xD4, 0x20, 0, 0x21};
			memcpy(&pm[base + 0x20], link, sizeof link);
		}
		for (int n = 0; n < 3; n++) {
			size_t at = first + 20 * (size_t)n;
			const uint8_t rec[12] = {0xF4, 212, (uint8_t)n, 0, 0x55, 0xFF, 0xFF, 0xFF, 8, 0, (uint8_t)(at + 20), (uint8_t)((at + 20) >> 8)};
			memcpy(&pm[base + at], rec, 12);
			memset(&pm[base + at + 12], 0x11 * (n + 1), 8);
		}
		b.img2 = pm;
		R.emu__DOT__hps_io__DOT__sim_size = b.img2.size();
		R.emu__DOT__hps_io__DOT__sim_mounted = 4;
		b.ticks(30);
		uint64_t t1 = b.clocks;
		bool early = false;
		while (b.clocks < t1 + 2000000 && !(R.emu__DOT__pd_done && !R.emu__DOT__cpu_reset)) {
			if (!R.emu__DOT__cpu_reset && !R.emu__DOT__pd_done) early = true;
			b.tick();
		}
		CHECK(R.emu__DOT__pd_done && !R.emu__DOT__cpu_reset, "the date walk ends and the CPU starts");
		CHECK(!early, "the CPU out of reset before the date is in PMM");
#ifdef NGAGE_DEBUG
		CHECK_EQ(R.emu__DOT__pd_patched, 2, "date records written");
#endif
		const uint64_t day = (731958ull + 152) * 86400000000ull;   // 2004-06-01, the bench's RTC
		uint64_t got[3];
		const size_t data = base + first + 12;
		for (int n = 0; n < 3; n++) memcpy(&got[n], &b.ddr[0x02200000 + data + 20 * n], 8);
		CHECK_EQ(got[0], day, "the date in record 0");
		CHECK_EQ(got[1], day, "the date in record 1");
		CHECK_EQ(got[2], 0x3333333333333333ull, "record 2 (the alarm)");
		memcpy(&pm[data], &day, 8);
		memcpy(&pm[data + 20], &day, 8);
		CHECK(memcmp(&b.ddr[0x02200000], pm.data(), pm.size()) == 0, "nothing else in PMM changed");
		CHECK_EQ(b.s1_writes, writes_before, "the date is not written to the file");
		// a reset of the phone writes it again
		memset(&b.ddr[0x02200000 + data], 0x77, 8);
		R.emu__DOT__hps_io__DOT__sim_status[0] = 1;
		b.ticks(200);
		R.emu__DOT__hps_io__DOT__sim_status[0] = 0;
		t1 = b.clocks;
		while (b.clocks < t1 + 2000000 && !(R.emu__DOT__pd_done && !R.emu__DOT__cpu_reset)) b.tick();
		memcpy(&got[0], &b.ddr[0x02200000 + data], 8);
		CHECK_EQ(got[0], day, "the date in record 0 after a reset");
		// back to the plain image for the checks below
		b.img2 = plain;
		R.emu__DOT__hps_io__DOT__sim_size = b.img2.size();
		R.emu__DOT__hps_io__DOT__sim_mounted = 4;
		b.ticks(30);
		t1 = b.clocks;
		while (R.emu__DOT__pm_loading && b.clocks < t1 + 500000) b.tick();
		CHECK(memcmp(&b.ddr[0x02200000], b.img2.data(), b.img2.size()) == 0, "the plain PMM mounted again");
		b.cpu_writes.clear();
	};
	check_date(false);
	download(4, cs1);
	CHECK(memcmp(&b.ddr[0x01400000], b.img1.data() + (4u << 20), 4u << 20) == 0, "CS1 reload preserves C:");

	// Exercise both debug writers through the shared DDR3 loader. Send
	// "TEST" to STI, then read the date register to trigger a trace dump.
	{
		const uint32_t debug_prog[] = {
			0xe59f0010, 0xe59f1010, 0xe5801000, 0xe59f000c, 0xe5901000, 0xeafffffe,
			0x0de00000, 0x54534554, 0x0c1f0100
		};
		std::vector<uint8_t> rom(sizeof debug_prog);
		memcpy(rom.data(), debug_prog, sizeof debug_prog);
		download(3, rom);
		b.ticks(200000);
		if (debugger) {
			CHECK_EQ(b.dm.half(0x331F0008u), 1, "first runtime STI record");
			CHECK(!memcmp(&b.dm.byte(0x331F0130u), "TEST", 4), "runtime STI byte order");
			CHECK_EQ(b.dm.byte(0x331F0134u), 15, "all four STI lanes");
			CHECK(memcmp(&b.ddr[0x02000000], "NGAGETRC", 8) == 0, "hardware trace header in DDR3");
		}
		CHECK(!b.ddr_stray, "unexpected DDR3 write during debug capture");
	}

	// Each run of this ARM program clears one halfword on each chip. Load
	// r0-r8 from the literal pool, send the four AMD program writes to CS1,
	// then repeat with base zero for CS0 and spin. Changes while the menu
	// stays open wait for another opening or the explicit Save button.
	b.infos.clear();
	for (uint32_t i = 0; i < 3; ++i) {
		const uint32_t c = 0x3FFE - i * 2, pm = 0x5FFE - i * 2;
		const uint32_t save_prog[] = {
			0xe28f0028, 0xe89001ff, 0xe18030b1, 0xe18040b2, 0xe18050b1, 0xe1c760b0,
			0xe3a00000, 0xe18030b1, 0xe18040b2, 0xe18050b1, 0xe1c860b0, 0xeafffffe,
			0x02000000, 0xaaa, 0x554, 0xaa, 0x55, 0xa0, 0, 0x02400000 + c, 0x00ff0000 + pm
		};
		std::vector<uint8_t> rom(sizeof save_prog);
		memcpy(rom.data(), save_prog, sizeof save_prog);
		download(3, rom);
		b.ticks(50000);
		CHECK_EQ(b.dm.half(0x32400000 + c), 0, "guest changed C:");
		CHECK_EQ(b.dm.half(0x33200000 + pm), 0, "guest changed PMM");
		CHECK_EQ(b.s1_writes, i * 2, "no writes without a new OSD opening");
		b.disk_led = false;
		if (i < 2) {
			b.t->OSD_STATUS = 0;
			b.ticks(20);
			b.t->OSD_STATUS = 1;
		} else {
			R.emu__DOT__hps_io__DOT__sim_status[0] = 1u << 7;
			b.ticks(20);
			R.emu__DOT__hps_io__DOT__sim_status[0] = 0;
		}
		b.ticks(30000);
		CHECK(b.disk_led && !(b.t->LED_DISK & 1), "disk activity during OSD save finished");
		CHECK_EQ(b.s1_writes, (i + 1) * 2, "one 4 KiB write per drive");
		CHECK(memcmp(&b.ddr[0x01400000], b.img1.data() + (4u << 20), 4u << 20) == 0, "OSD saved C:");
		CHECK(memcmp(&b.ddr[0x02200000], b.img2.data(), b.img2.size()) == 0, "OSD saved PMM");
		CHECK(b.infos.empty(), "no message for automatic or manual saves");
	}
	b.t->OSD_STATUS = 0;
	printf("OSD saves: both drives, once per opening or manual request\n");

	const auto check_nem4 = [&]() {
		// Switch while both QD saves are mounted. Until F4 is also replaced, the
		// mixed sizes must hold the CPU. The NEM-4 program then loads the mounted
		// PMM, reads CS2 at two mirrors and scans port E with only D1 driven.
		const uint32_t nem4_prog[] = {
			0xe59f002c, 0xe5901000, 0xe59f2028, 0xe5923000, 0xe59f0024, 0xe5900000,
			0xe59f4020, 0xe59f5020, 0xe5845000, 0xe594400c,
			0xe59f2018, 0xe882001b, 0xeafffffe,
			0x04000000, 0x04800000, 0x007f0000, 0x0c150400, 0x1d020000, 0x0a000000
		};
		std::vector<uint8_t> nem4_cs0(sizeof nem4_prog);
		memcpy(nem4_cs0.data(), nem4_prog, sizeof nem4_prog);
		b.cpu_writes.clear();
		b.download(3, nem4_cs0, true, 8u << 20);
		b.ticks(20000);
		CHECK(!R.emu__DOT__images_in && b.cpu_writes.empty(), "mixed firmware sizes hold the CPU");
		R.emu__DOT__hps_io__DOT__sim_joy0 = 1u << 9; // Menu
		const std::vector<uint8_t> cs2_prefix = {0x78, 0x56, 0x34, 0x12};
		b.download(4, cs2_prefix, true, 16u << 20, 8u << 20);
		CHECK(R.emu__DOT__nem4 && R.emu__DOT__images_in, "8 + 16 MiB selects NEM-4");
		bt_action(18);
		CHECK(bt_mask() == 4 && b.t->UART_DTR, "Bluetooth stays disabled on NEM-4");
		CHECK(memcmp(&b.ddr[0x01800000], cs2_prefix.data(), cs2_prefix.size()) == 0, "F4 second half lands in CS2");
		CHECK(memcmp(&b.ddr[0x01400000], b.img1.data() + (4u << 20), 4u << 20) == 0, "NEM-4 CS2 load preserves C:");
		b.ticks(50000);
		R.emu__DOT__hps_io__DOT__sim_joy0 = 0;
		CHECK_EQ(b.cpu_writes.size(), 5, "NEM-4 test program executes");
		if (b.cpu_writes.size() >= 5) {
			CHECK(b.cpu_writes[0] == std::make_pair(0x0C150400u, 0x1D020000u), "NEM-4 drives only D1 low");
			CHECK(b.cpu_writes[1] == std::make_pair(0x0A000000u, 0x3C3C3C3Cu), "NEM-4 uses the mounted PMM at 0x007F0000");
			CHECK(b.cpu_writes[2] == std::make_pair(0x0A000004u, 0x12345678u), "NEM-4 CS2 array read");
			CHECK(b.cpu_writes[3] == std::make_pair(0x0A000008u, 0x12345678u), "NEM-4 CS2 mirror read");
			CHECK(b.cpu_writes[4] == std::make_pair(0x0A00000Cu, 0x3Eu), "the normal MiSTer Menu binding grounds E0 on NEM-4");
		}
		check_date(true);
	};
	if (firmware_only) {
		check_nem4();
		if (debugger) {
			// ldr r0, =STI; mov r1, #'Z'; strb r1, [r0]; b .
			const uint32_t program[] = {0xe59f0008, 0xe3a0105a, 0xe5c01000, 0xeafffffe, 0x0de00000};
			std::vector<uint8_t> image(sizeof program);
			memcpy(image.data(), program, sizeof program);
			b.download(3, image, true, 8u << 20);
			b.ticks(100000);
			CHECK_EQ(b.dm.half(0x331F0008u), 2, "STI sequence survives warm reset");
			CHECK_EQ(b.dm.byte(0x331F0150u), 'Z', "STI payload in DDR");
			while (b.clocks < 26010000) b.tick();
			CHECK_EQ(b.dm.byte(0x331FF7F8u), 1, "first snapshot sealed at 104 MHz");
			CHECK(!b.ddr_stray, "debug writes inside the diagnostic window");
		} else CHECK(!b.debug_writes, "no debugger writes in the default build");
		CHECK_EQ(b.dm.protocol_errors, 0, "DDRAM port protocol errors");
		CHECK(!b.dm.bad_access, "DDR3 accesses stay inside the model");
		return sim::finish("firmware profiles");
	}

	// A second program drives the real LCD interface as the firmware does: it
	// wakes the panel (SLPOUT, DISPON), sets 12-bit pixels and MADCTL 0xD4,
	// and sends RAMWR and a whole frame, pixel (x, y) = pattern(x, y), two
	// pixels a FIFO word, waiting for room in the queue; then it stores a mark
	// in SDRAM.
	//   ldr r0, =0x0C121200; ldr r1, =0x09280000; ldr r3, =0x09240000
	//   str r1, [r0]; mov r2, #0x11; str r2, [r0, #8]; mov r2, #0x29; str r2, [r0, #8]
	//   mov r2, #0x3A; str r2, [r0, #8]; str r3, [r0]; mov r2, #3; str r2, [r0, #8]
	//   str r1, [r0]; mov r2, #0x36; str r2, [r0, #8]; str r3, [r0]; mov r2, #0xD4; str r2, [r0, #8]
	//   str r1, [r0]; mov r2, #0x2C; str r2, [r0, #8]; ldr r2, =0x8924D67F; str r2, [r0]
	//   mov r4, #0
	// row:  mov r5, #0
	// pair: and r6, r5, #15; and r7, r4, #15; orr r6, r7, r6, lsl #4
	//   mov r7, r5, lsr #4; add r7, r7, r4, lsr #4; and r7, r7, #15; orr r6, r7, r6, lsl #4
	//   add r8, r5, #1; and r9, r8, #15; and r7, r4, #15; orr r9, r7, r9, lsl #4
	//   mov r7, r8, lsr #4; add r7, r7, r4, lsr #4; and r7, r7, #15; orr r9, r7, r9, lsl #4
	//   orr r6, r6, r9, lsl #16
	// wait: ldr r7, [r0, #4]; tst r7, #4; beq wait; str r6, [r0, #8]
	//   add r5, r5, #2; cmp r5, #176; blo pair; add r4, r4, #1; cmp r4, #208; blo row
	//   mov r0, #0x0A000000; ldr r1, =0x600D0001; str r1, [r0]; b .
	static const uint32_t lcd_prog[] = {
		0xE59F00D8, 0xE59F10D8, 0xE59F30D8, 0xE5801000, 0xE3A02011, 0xE5802008,
		0xE3A02029, 0xE5802008, 0xE3A0203A, 0xE5802008, 0xE5803000, 0xE3A02003,
		0xE5802008, 0xE5801000, 0xE3A02036, 0xE5802008, 0xE5803000, 0xE3A020D4,
		0xE5802008, 0xE5801000, 0xE3A0202C, 0xE5802008, 0xE59F208C, 0xE5802000,
		0xE3A04000, 0xE3A05000, 0xE205600F, 0xE204700F, 0xE1876206, 0xE1A07225,
		0xE0877224, 0xE207700F, 0xE1876206, 0xE2858001, 0xE208900F, 0xE204700F,
		0xE1879209, 0xE1A07228, 0xE0877224, 0xE207700F, 0xE1879209, 0xE1866809,
		0xE5907004, 0xE3170004, 0x0AFFFFFC, 0xE5806008, 0xE2855002, 0xE35500B0,
		0x3AFFFFE8, 0xE2844001, 0xE35400D0, 0x3AFFFFE4, 0xE3A0040A, 0xE59F1014,
		0xE5801000, 0xEAFFFFFE, 0x0C121200, 0x09280000, 0x09240000, 0x8924D67F,
		0x600D0001
	};
	const auto drawn = std::make_pair(0x0A000000u, 0x600D0001u);
	auto draw = [&](const char *what) {
		uint64_t t1 = b.clocks;
		while ((b.cpu_writes.empty() || b.cpu_writes.back() != drawn) && b.clocks < t1 + 80000000) b.tick();
		CHECK(!b.cpu_writes.empty() && b.cpu_writes.back() == drawn, what);
		return b.clocks - t1;
	};
	memcpy(cs0.data(), lcd_prog, sizeof lcd_prog);
	b.infos.clear();
	b.cpu_writes.clear();
	download(3, cs0);
	CHECK(memcmp(&b.ddr[0x02200000], b.img2.data(), b.img2.size()) == 0, "CS0 reload preserves PMM");
	b.ticks(20000);
	printf("LCD program: the frame drawn in %llu clocks\n", (unsigned long long)draw("the LCD program's frame"));
	CHECK(b.infos.empty(), "a message for the start or for the first frame");
	b.frame();
	f = b.frame();
	f.write_ppm(out + "/top_portrait.ppm");
	printf("portrait frame %dx%d: %s\n", f.w, f.h, compare(f, 0, "the CPU's picture") == 0 ? "matches" : "differs");
	CHECK(b.t->LED_USER, "LED_USER off with the panel lit");

	// rotation
	for (int rot : {1, 2}) {
		R.emu__DOT__hps_io__DOT__sim_status[0] = (uint32_t)rot << 1;
		b.frame();
		f = b.frame();
		f.write_ppm(out + (rot == 1 ? "/top_cw.ppm" : "/top_ccw.ppm"));
		compare(f, rot, rot == 1 ? "turned clockwise" : "turned anticlockwise");
		CHECK_EQ(b.t->VIDEO_ARX, H, "aspect X turned");
		CHECK_EQ(b.t->VIDEO_ARY, W, "aspect Y turned");
	}
	R.emu__DOT__hps_io__DOT__sim_status[0] = 0;

	// the OSD's video options through video_freak, at 1080p: the aspect
	// ratio [ARC2] (status 122:121 = 3) is 2:0 to the scaler; V-Integer
	// scaling (status 14) asks for 5x, 880x1040 (bit 12 set: a size, not a
	// ratio); the vertical crop (status 9) cuts the 208 lines to 180 for 6x,
	// centred (lines 14-193), moved by the offset (status 13:10; 5 is +10
	// lines), whatever height Main reports (1040, the integer-scaled one
	// its vscale_mode 1-3 send, is the case on the user's MiSTer); turned,
	// the crop is not offered and the frame stays whole
	b.t->HDMI_WIDTH = 1920; b.t->HDMI_HEIGHT = 1080;
	R.emu__DOT__hps_io__DOT__sim_status[3] = 3u << (121 - 96);
	b.frame(); b.frame();
	CHECK_EQ(b.t->VIDEO_ARX, 2, "aspect X [ARC2]");
	CHECK_EQ(b.t->VIDEO_ARY, 0, "aspect Y [ARC2]");
	R.emu__DOT__hps_io__DOT__sim_status[3] = 0;
	R.emu__DOT__hps_io__DOT__sim_status[0] = 1u << 14;
	b.frame(); b.frame();
	CHECK_EQ(b.t->VIDEO_ARX, 0x1000 | 5 * W, "V-Integer X");
	CHECK_EQ(b.t->VIDEO_ARY, 0x1000 | 5 * H, "V-Integer Y");
	auto crop = [&](int off, int top, const char *what) {
		b.frame(); b.frame();
		sim::Image c = b.frame();
		if (c.w != W || c.h != 180) { sim::fail("%s: frame is %dx%d, want %dx180", what, c.w, c.h, W); return; }
		int bad = 0;
		for (int y = 0; y < 180; y++)
			for (int x = 0; x < W; x++)
				if (c.get(x, y) != sim::rgb565_to_888(to565(pattern(x, y + top))) && bad++ < 4)
					sim::fail("%s: pixel (%d,%d) = %06x, want line %d of the picture", what, x, y, c.get(x, y), y + top);
		if (bad > 4) sim::fail("%s: %d pixels differ", what, bad);
		printf("vertical crop, offset %+d: %s (lines %d-%d)\n", off, bad ? "differs" : "matches", top, top + 179);
	};
	b.t->HDMI_HEIGHT = 1040;
	R.emu__DOT__hps_io__DOT__sim_status[0] = 1u << 9;
	crop(0, 14, "vertical crop");
	CHECK_EQ(b.t->VIDEO_ARX, 2288, "cropped aspect X");   // 176:180 (176*208 : 208*180, normalised)
	CHECK_EQ(b.t->VIDEO_ARY, 2340, "cropped aspect Y");
	R.emu__DOT__hps_io__DOT__sim_status[0] = 1u << 9 | 5u << 10;
	crop(10, 24, "vertical crop, offset +10");
	R.emu__DOT__hps_io__DOT__sim_status[0] = 1u << 9 | 1u << 1;
	b.frame(); b.frame();
	f = b.frame();
	if (f.w != H || f.h != W) sim::fail("turned with the crop on: frame is %dx%d, want %dx%d", f.w, f.h, H, W);
	R.emu__DOT__hps_io__DOT__sim_status[0] = 0;
	b.t->HDMI_WIDTH = 0; b.t->HDMI_HEIGHT = 0;
	b.frame(); b.frame();
	compare(b.frame(), 0, "whole again");

	// the debug overlay's data rows are black and white over the picture
	R.emu__DOT__hps_io__DOT__sim_status[0] = 1u << 8;
	b.frame();
	f = b.frame();
	for (int y = 0; y < 127; y++)
		for (int x = 16; x < 48; x++)
			if ((y < 3) || (y >= 8 && y % 4 != 3))
				CHECK(f.get(x, y) == 0 || f.get(x, y) == 0xFFFFFF, "an overlay row that is not black and white");
	// the OSD's reset starts the program again, with no message
	R.emu__DOT__hps_io__DOT__sim_status[0] = 1;
	b.ticks(20);
	CHECK(R.emu__DOT__cpu_reset, "the OSD's reset holds the CPU");
	b.infos.clear();
	b.cpu_writes.clear();
	R.emu__DOT__hps_io__DOT__sim_status[0] = 0;
	b.ticks(20000);
	draw("the LCD program's frame after a reset");
	b.frame();
	compare(b.frame(), 0, "the picture drawn again after a reset");
	CHECK(b.infos.empty(), "a message after the OSD's reset");
	printf("reset: checked through the CPU, the LCD interface and the video outputs\n");
	check_nem4();

	// The remaining messages warn about read-only and wrong-sized files.
	// Test these last because they change the mounted drives.
	{
		auto wait_for = [&](size_t n, uint64_t limit) {
			uint64_t t1 = b.clocks;
			while (b.infos.size() < n && b.clocks < t1 + limit) b.tick();
			b.ticks(200);
		};
		auto mount = [&](int slot_bit, uint64_t size, bool readonly) {
			b.infos.clear();
			R.emu__DOT__hps_io__DOT__sim_size = size;
			R.emu__DOT__hps_io__DOT__sim_readonly = readonly;
			R.emu__DOT__hps_io__DOT__sim_mounted = slot_bit;
			wait_for(1, 2000);
			uint64_t t1 = b.clocks;
			while ((R.emu__DOT__fs_loading || R.emu__DOT__pm_loading) && b.clocks < t1 + 30000000) b.tick();
			CHECK(!R.emu__DOT__fs_loading && !R.emu__DOT__pm_loading, "a save file still loading");
		};
		mount(2, 4u << 20, true);
		CHECK(b.infos == std::vector<int>{2}, "message 2 (C: read-only: no saves)");
		mount(4, 64u << 10, true);
		CHECK(b.infos == std::vector<int>{4}, "message 4 (PMM read-only)");
		mount(2, 12345, false);
		CHECK(b.infos == std::vector<int>{1}, "message 1 (C: save file must be 4 or 8 MB)");
		mount(4, 12345, false);
		CHECK(b.infos == std::vector<int>{3}, "message 3 (PMM save must be 64 KiB)");
		R.emu__DOT__hps_io__DOT__sim_readonly = 0;
		printf("messages: firmware and save file warnings\n");
	}
	if (b.chip.errors) sim::fail("the SDRAM chip model reported %d error(s)", b.chip.errors);
	CHECK(debugger || !b.debug_writes, "no debugger writes in the default build");
	if (b.dm.protocol_errors) sim::fail("%d DDRAM port protocol error(s)", b.dm.protocol_errors);
	CHECK(!b.dm.bad_access, "DDR3 access outside the model");
	printf("SDRAM: %llu refreshes, %llu reads, %llu writes; DDR3: %llu reads\n", (unsigned long long)b.chip.refreshes,
		(unsigned long long)b.chip.reads, (unsigned long long)b.chip.writes, (unsigned long long)b.dm.reads);

	printf("%llu clocks\n", (unsigned long long)b.clocks);
	return sim::finish("emu");
}
