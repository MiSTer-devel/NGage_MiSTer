// SPDX-License-Identifier: GPL-2.0-or-later
// Main handshake and CBUS traffic on the same UART.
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
	void receive(int byte, bool valid = true) {
		t.rxd = 0; tick(bit);
		for (int i = 0; i < 8; ++i) {
			t.rxd = (byte >> i) & 1;
			tick(bit);
		}
		t.rxd = valid; tick(bit); t.rxd = 1;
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
	void start(bool host) {
		t.host = host; t.guest = !host; tick();
		t.host = t.guest = 0;
		expect(host ? 0xf8 : 0xf9);
	}
	void disconnect() {
		t.stop = 1; tick(4); t.stop = 0; tick(4);
		CHECK(!t.setup && !t.linked && t.rts_n && t.txd, "UART idle after disconnect");
	}
	void test() {
		t.host = t.guest = t.stop = t.controller_reset = 0;
		t.dsr_n = t.cts_n = 0;
		t.rxd = 1;
		t.reset = 1; tick(5); t.reset = 0; tick(5);
		CHECK(!t.setup && !t.linked && t.rts_n && t.txd, "offline by default");

		start(true);
		receive(0xf2);
		CHECK(!t.setup && !t.linked && failures == 1, "F2 alone cannot start a game");
		start(true);
		receive(0x80); receive(0xf1); receive(0xf2);
		CHECK(!t.setup && !t.linked && failures == 2, "reject an old screen transfer");
		start(false);
		receive(0xf1); receive(0xf2, false);
		CHECK(!t.setup && !t.linked && failures == 3, "reject a framing error");
		start(false);
		receive(0xf1);
		disconnect();
		receive(0xf2);
		CHECK(resets == 0 && failures == 3, "cancel before commit leaves the phone running");

		// The pulse can end before CTS is asserted. A slow Main must get
		// only one request, even past the old 250 ms retry interval.
		t.cts_n = 1; tick(4);
		t.host = 1; tick(); t.host = 0; tick(12 * bit);
		CHECK(t.setup && t.txd && !t.rts_n, "hold request until CTS");
		t.cts_n = 0;
		expect(0xf8);
		for (int i = 0; i < 1000000; ++i) {
			tick();
			if (!t.txd) { CHECK(false, "duplicate request"); break; }
		}
		receive(0xf1); receive(0xf2);
		CHECK(t.linked && !t.setup && resets == 1, "host and reset once");
		disconnect();
		CHECK(resets == 2 && losses == 0, "disconnect resets once");

		start(false);
		receive(0xf1); receive(0xf2);
		CHECK(t.linked && !t.setup && resets == 3, "join and reset once");
		CHECK(t.txd && !t.rts_n, "UART ready for CBUS");
		t.controller_reset = 1; tick(); t.controller_reset = 0;
		expect(0); expect(0);
		CHECK_EQ(t.status, 0, "waiting for controller reset echo");
		receive(0); receive(0); tick(6);
		CHECK_EQ(t.status, 0x84, "first controller reset after setup");
		t.dsr_n = 1; tick(8);
		CHECK(losses == 1 && t.linked && resets == 3, "loss leaves the phone running");
		disconnect();
		CHECK(resets == 4, "disconnect after loss returns to offline");

		t.cts_n = 1; t.host = 1;
		tick(4 * 3686400 + 20);
		CHECK(!t.setup && failures == 4 && resets == 4, "timeout with a held action");
		t.host = 0; t.cts_n = t.dsr_n = 0; tick(10);
		start(true);
		receive(0xf1); receive(0xf2);
		CHECK(t.linked && resets == 5 && failures == 4, "fresh request after timeout");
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
