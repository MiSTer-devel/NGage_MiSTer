// SPDX-License-Identifier: GPL-2.0-or-later
// OSD control, setup screen and handoff to the packet UART.
#include "Vbt_setup_tb.h"
#include "common.h"

namespace {
constexpr int bit = 16;
struct Bench {
	Vbt_setup_tb t;
	int resets = 0, failures = 0, losses = 0;

	void tick(int n = 1) {
		while (n--) {
			t.clk = 0; t.eval();
			t.clk = 1; t.eval();
			resets += t.restart;
			failures += t.failed;
			losses += t.lost;
		}
	}
	void receive(int byte) {
		t.rxd = 0; tick(bit);
		for (int i = 0; i < 8; ++i) {
			t.rxd = (byte >> i) & 1;
			tick(bit);
		}
		t.rxd = 1; tick(bit);
	}
	void expect(int byte) {
		for (int i = 0; i < 20 && t.txd; ++i) tick();
		CHECK(!t.txd, "missing start bit");
		tick(bit + bit / 2);
		int got = 0;
		for (int i = 0; i < 8; ++i) {
			got |= t.txd << i;
			tick(bit);
		}
		CHECK_EQ(got, byte, "setup UART byte");
		CHECK(t.txd, "missing stop bit");
		tick(bit / 2);
	}
	void test() {
		t.host = t.guest = t.stop = t.osd_open = t.joy = t.ps2_key = 0;
		t.dsr_n = t.cts_n = t.controller_reset = 0;
		t.rxd = 1;
		t.reset = 1; tick(5); t.reset = 0; tick(5);
		CHECK(!t.setup && !t.linked && !t.visible, "offline by default");

		t.host = 1; tick(); t.host = 0;
		expect(0xf8);
		receive(0xf2);
		CHECK(!t.linked, "ignore start before first screen");
		receive(0x80);
		for (int i = 0; i < 256; ++i) receive(i == 0 ? 0x80 : i);
		CHECK(!t.visible && !t.linked, "bitmap data cannot trigger commands");
		receive(0xf1);
		t.x = 0; t.y = 40; tick(5);
		CHECK(t.visible && t.rgb == 0x573f, "first pixel on the title row");
		t.x = 1; tick(5);
		CHECK_EQ(t.rgb, 0x08c4, "adjacent background pixel");
		// Exercise all three banks, the last column and the scanline padding.
		receive(0x8f);
		for (int i = 0; i < 256; ++i) receive(i ^ 0x5a);
		for (int y = 0; y < 8; ++y) {
			t.y = 160 + y;
			for (int x = 0; x < 176; ++x) {
				t.x = x; tick(2);
				int byte = (32 * y + x / 8) ^ 0x5a;
				CHECK_EQ(t.rgb, (byte & (0x80 >> (x % 8))) ? 0xffff : 0x08c4, "last row");
			}
		}
		t.x = 0; t.y = 40; tick(2);
		CHECK_EQ(t.rgb, 0x573f, "earlier row survives partial update");
		t.osd_open = 1; t.ps2_key = 0x65a; tick(5);
		CHECK(t.txd, "ignore OSD selection key");
		t.osd_open = 0; t.ps2_key = 0x31c; tick();
		expect(0x9c);
		t.joy = 16; tick();
		expect(0xd4);
		tick(12);
		CHECK(t.txd, "held buttons do not repeat");
		receive(0xf3);
		CHECK(!t.setup && !t.linked && !t.visible && resets == 0, "cancel without reset");

		t.guest = 1; tick(); t.guest = 0;
		expect(0xf9);
		receive(0xf1);
		// Hold a key behind CTS while Linux takes over the port.
		t.cts_n = 1; tick(4);
		t.joy = 1; tick(); t.joy = 0;
		receive(0xf2);
		CHECK(t.linked && !t.visible && !t.setup && resets == 1, "join and reset once");
		t.cts_n = 0;
		for (int i = 0; i < 10 * bit; ++i) {
			tick();
			CHECK(t.txd && !t.rts_n, "no setup key in the packet stream");
		}
		t.controller_reset = 1; tick(); t.controller_reset = 0;
		expect(0); expect(0);
		CHECK_EQ(t.status, 0, "waiting for controller reset echo");
		receive(0); receive(0); tick(6);
		CHECK_EQ(t.status, 0x84, "first controller reset after setup");
		t.dsr_n = 1; tick(8);
		CHECK(losses == 1 && t.linked && resets == 1, "loss leaves the phone running");
		t.stop = 1; tick(4); t.stop = 0;
		CHECK(!t.linked && resets == 2 && t.rts_n && t.txd, "disconnect and return to offline");

		t.cts_n = 1; t.host = 1; tick(); t.host = 0;
		tick(4 * 3686400 + 20);
		CHECK(!t.setup && failures == 1 && resets == 2, "missing binary leaves phone alone");
	}
};
}

int main(int argc, char** argv) {
	Verilated::commandArgs(argc, argv);
	Bench bench;
	bench.test();
	bench.t.final();
	return sim::finish("bt-setup");
}
