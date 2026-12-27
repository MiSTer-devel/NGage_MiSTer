// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise the bridge at both boundaries, CBUS and the HPS UART pins.
// With --log, replay each HCI packet in order (without the guest delays).
#include "Vbt_module.h"
#include "common.h"
#include <fstream>
#include <sstream>

namespace {
using Bytes = std::vector<uint8_t>;
constexpr int bit = 16;     // CLK_HZ / 230400 in the bench
constexpr int byte_time = 10 * bit;

Bytes frame(const Bytes &p) {
	Bytes f{uint8_t(p.size() >> 8), uint8_t(p.size())};
	f.insert(f.end(), p.begin(), p.end());
	return f;
}

int word(const Bytes &p, size_t i) {
	return (p[i] << 8) | (i + 1 < p.size() ? p[i+1] : 0);
}

struct Bench {
	Vbt_module t;
	Bytes sent;
	int timer = 0, index = 0, value = 0, irqs = 0;

	void tick(int n = 1) {
		while (n--) {
			t.clk = 0; t.eval();
			t.clk = 1; t.eval();
			irqs += t.irq;
			if (t.reset) continue;
			if (!timer) {
				if (t.uart_txd) continue;
				timer = bit + bit / 2;
				index = value = 0;
			} else if (!--timer) {
				if (index == 8) {
					CHECK(t.uart_txd, "missing TX stop bit");
					sent.push_back(value);
				} else {
					value |= t.uart_txd << index++;
					timer = bit;
				}
			}
		}
	}

	void power() {
		t.bridge = 1;
		t.uart_rxd = 1;
		t.uart_cts_n = t.wr = t.rd = 0;
		t.reset = 1; tick(4);
		t.reset = 0; tick(4);
		CHECK(!t.uart_rts_n && t.uart_txd, "UART idle after power-on");
	}

	void wr(int reg, int data) {
		t.wr = 1; t.rn = reg; t.wdata = data;
		tick();
		t.wr = 0;
	}

	int rd(int reg) {
		if (t.busy) tick();  // CBUS waits for the previous write to take effect.
		t.rd = 1; t.rn = reg; t.eval();
		CHECK(!t.busy, "unexpected CBUS wait");
		int data = t.rdata;
		tick();
		t.rd = 0;
		return data;
	}

	void rx(int b, bool stop = true) {
		CHECK(!t.uart_rts_n, "sender blocked by RTS");
		t.uart_rxd = 0; tick(bit);
		for (int i = 0; i < 8; i++) {
			t.uart_rxd = (b >> i) & 1; tick(bit);
		}
		t.uart_rxd = stop; tick(bit);
		t.uart_rxd = 1;
	}

	void inject(const Bytes &p) {
		for (auto b : frame(p)) rx(b);
		tick(6);
	}

	void expect_tx(const Bytes &p) {
		tick((p.size()+2) * (byte_time+1) + 10);
		CHECK(sent == frame(p), "TX mismatch for %zu-byte CBUS packet (%zu bytes on wire)", p.size(), sent.size());
		sent.clear();
	}

	void restart() {
		wr(6, 1);
		expect_tx({});
		CHECK_EQ(rd(6), 0, "wait for reset echo");
		inject({});
		CHECK_EQ(rd(6), 0x84, "reset completed");
		CHECK_EQ(rd(9), 8, "reset reason");
		wr(10, 0x8000);
		CHECK_EQ(rd(6), 0x44, "buffer size available");
		CHECK_EQ(rd(8), 520, "buffer size");
	}

	void commit(const Bytes &p) {
		for (size_t i = 0; i < p.size(); i += 2) wr(0, word(p, i));
		wr(8, 0xc000 | p.size());
	}

	void transmit(const Bytes &p, bool stall = false) {
		if (stall) {
			t.uart_cts_n = 1;
			wr(8, 0x8000 | p.size());
			CHECK_EQ(rd(6), 0x44, "space granted");
			CHECK_EQ(rd(8), p.size(), "room");
		}
		int before = irqs;
		commit(p);
		if (stall) {
			tick(3 * byte_time);
			CHECK(sent.empty() && t.uart_txd, "sent despite CTS");
			t.uart_cts_n = 0;
		}
		CHECK_EQ(rd(6), 4, "no early ACK");
		expect_tx(p);
		CHECK_EQ(irqs - before, 1, "one write IRQ");
		CHECK_EQ(rd(6), 0x44, "ACK without local reply");
		CHECK_EQ(rd(8), 0x4000 | p.size(), "commit length");
		CHECK_EQ(rd(1), 0, "no offline packet");
	}

	void consume(const Bytes &p) {
		CHECK_EQ(rd(6), 0x14, "packet arrived");
		CHECK_EQ(rd(6), 4, "status cleared");
		CHECK_EQ(rd(1), p.size(), "length");
		for (size_t i = 0; i < p.size(); i += 2) CHECK_EQ(rd(0), word(p, i), "RX word");
		CHECK_EQ(rd(1), 0, "packet consumed");
	}

	void receive(const Bytes &p) {
		int before = irqs;
		inject(p);
		CHECK_EQ(irqs - before, 1, "one receive IRQ");
		consume(p);
	}

	void test() {
		const Bytes cmd{1,0,5,16,0}, evt{4,0,1,1,0};
		Bytes big(520);
		for (size_t i = 0; i < big.size(); i++) big[i] = i * 37;
		power();
		restart();
		transmit(cmd, true);
		transmit(big);
		receive(big);

		// The first packet must survive until read even when the next
		// packet fills the queue enough to stop the sender.
		inject(evt);
		auto f = frame(big);
		size_t i = 0;
		while (i < f.size() && !t.uart_rts_n) rx(f[i++]);
		CHECK(i >= 256 && i < f.size(), "RTS failed to stop sender");
		consume(evt);
		tick(20);
		while (i < f.size()) rx(f[i++]);
		tick(6);
		consume(big);

		// Reset during simultaneous TX and RX. Finish the old frame in
		// each direction, drop the old reply, then resume at the echo.
		commit(cmd);
		rx(0); rx(evt.size());
		wr(6, 1);
		for (auto b : evt) rx(b);
		tick(4 * byte_time);
		auto expected = frame(cmd);
		expected.insert(expected.end(), {0,0});
		CHECK(sent == expected, "reset split a TX frame");
		sent.clear();
		CHECK_EQ(rd(6), 0, "stale packet before echo");
		inject({});
		CHECK_EQ(rd(6), 0x84, "stale IRQ after reset");
		CHECK_EQ(rd(1), 0, "stale RX after reset");
		receive(evt);

		rx(2); rx(9); tick(10);
		CHECK(t.uart_rts_n, "oversized length accepted");
		power();
		rx(0, false); tick(10);
		CHECK(t.uart_rts_n, "bad stop bit accepted");
		power();
		restart();
	}

	void replay(const char *path) {
		std::ifstream log(path);
		std::string line;
		int tx = 0, rx = 0;
		while (std::getline(log, line)) {
			if (line.find("reset requested") != std::string::npos) restart();
			size_t pos = line.find("HCI");
			if (pos == std::string::npos || (line[pos+3] != '<' && line[pos+3] != '>')) continue;
			std::istringstream in(line.substr(pos+4));
			Bytes p;
			for (int b; in >> std::hex >> b;) p.push_back(b);
			if (line[pos+3] == '<') { transmit(p); tx++; }
			else { receive(p); rx++; }
		}
		CHECK(log.eof() && rx && tx, "expected a bidirectional trace in %s", path);
		printf("Replayed %d outbound and %d inbound packets from %s\n", tx, rx, path);
	}
};
} // namespace

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	Bench bench;
	bench.test();
	for (int i = 1; i+1 < argc; i++)
		if (std::string(argv[i]) == "--log") bench.replay(argv[++i]);
	bench.t.final();
	return sim::finish("bt-serial");
}
