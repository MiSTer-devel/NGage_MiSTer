// SPDX-License-Identifier: GPL-2.0-or-later
#include "screen.h"

#include <arpa/inet.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netdb.h>
#include <netinet/tcp.h>
#include <sys/ioctl.h>
#include <poll.h>
#include <sys/file.h>
#include <termios.h>
#include <unistd.h>

#include <algorithm>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <future>
#include <list>
#include <span>
#include <string>
#include <system_error>
#include <thread>
#include <utility>
#include <vector>

using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
#include "bluez.h"
using Bytes = std::span<const uint8_t>;
using Packet = std::vector<uint8_t>;
constexpr size_t MAX_PACKET = 520, MAX_CLIENTS = 8;
constexpr auto UART_FRAME_TIME = 23ms; // 522 bytes at 230400 baud, 8N1
constexpr uint8_t CMD = 1, ACL = 2, EVT = 4;
constexpr uint8_t VERSION[] = {1, 0, 0, 1, 1, 0, 0, 0};
constexpr uint8_t FEATURES[] = {0xff, 0xff, 0x0f, 0, 0, 0, 0, 0};
constexpr uint8_t BUFFERS[] = {0x53, 1, 0x40, 8, 0, 8, 0};
static volatile sig_atomic_t stopped;
static bool verbose;

static int check(int result, const char *what)
{
	if (result < 0) throw std::system_error(errno, std::generic_category(), what);
	return result;
}

static void nonblocking(int fd)
{
	check(fcntl(fd, F_SETFL, check(fcntl(fd, F_GETFL), "get flags") | O_NONBLOCK), "set flags");
}

static void tcp_options(int fd)
{
	int yes = 1;
	check(setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof yes), "TCP_NODELAY");
	nonblocking(fd);
}

static constexpr auto UART = "/dev/ttyS1";

static bool loaded()
{
	std::string name;
	std::ifstream("/tmp/RBFNAME") >> name;
	return name == "NGage";
}

static bool requested(int fd)
{
	int pins = 0;
	return ioctl(fd, TIOCMGET, &pins) == 0 && (pins & TIOCM_DSR);
}

struct Serial
{
	int fd;
	termios saved{};

	explicit Serial(const char *path)
	{
		if (!strcmp(path, UART))
		{
			if (!loaded()) throw std::runtime_error("Load the NGage core first");
			if (access("/tmp/uartmode7", F_OK)) throw std::runtime_error("Select NGage BT in the UART menu");
		}
		fd = check(open(path, O_RDWR | O_NOCTTY | O_NONBLOCK), path);
		check(flock(fd, LOCK_EX | LOCK_NB), "lock UART");
		check(tcgetattr(fd, &saved), "read UART settings");
		auto raw = saved;
		cfmakeraw(&raw);
		raw.c_cflag &= ~CSTOPB;
		raw.c_cflag |= CREAD | CLOCAL | CRTSCTS;
		check(cfsetspeed(&raw, B230400), "UART speed");
		check(tcsetattr(fd, TCSAFLUSH, &raw), "configure UART");
	}

	~Serial()
	{
		tcsetattr(fd, TCSANOW, &saved);
		close(fd);
	}
};

struct Phone
{
	int fd;
	unsigned id;
	btdev *controller = nullptr;
	Packet in, out;
	Clock::time_point disconnect_after{};
	bool failed = false;

	Phone(int fd, unsigned id) : fd(fd), id(id) {}
	Phone(const Phone &) = delete;
	~Phone()
	{
		btdev_destroy(controller);
		if (id != 1) close(fd);
	}

	void fail(const char *why)
	{
		if (!failed) fprintf(stderr, "Player %u: %s\n", id, why);
		failed = true;
	}

	void trace(char direction, Bytes packet) const
	{
		if (!verbose || packet.empty()) return;
		fprintf(stderr, "Player %u HCI%c", id, direction);
		for (auto b : packet) fprintf(stderr, " %02x", b);
		fputc('\n', stderr);
	}

	void queue(Bytes bytes)
	{
		if (out.size() + bytes.size() > 65536) return fail("output queue full");
		out.insert(out.end(), bytes.begin(), bytes.end());
	}

	void reply(Bytes packet)
	{
		trace('>', packet);
		if (packet.size() > MAX_PACKET) return fail("controller reply too large");
		out.push_back(packet.size() >> 8);
		out.push_back(packet.size() & 255);
		queue(packet);
	}

	static void send_h4(const iovec *iov, int count, void *cookie)
	{
		uint8_t kind = *static_cast<const uint8_t *>(iov[0].iov_base);
		if (kind != ACL && kind != EVT) return;
		Packet packet{kind, 0};
		for (int i = 1; i < count; ++i)
		{
			if (!iov[i].iov_len) continue;
			auto *p = static_cast<const uint8_t *>(iov[i].iov_base);
			packet.insert(packet.end(), p, p + iov[i].iov_len);
		}
		if (kind == EVT && packet.size() == 12 && packet[2] == 0x0c && !packet[4]) memcpy(packet.data() + 7, VERSION + 3, 5);
		if (kind == EVT && packet.size() == 15 && packet[2] == 0x0b && !packet[4]) memcpy(packet.data() + 7, FEATURES, 8);
		static_cast<Phone *>(cookie)->reply(packet);
	}

	void reset()
	{
		btdev_destroy(controller);
		controller = btdev_create(BTDEV_TYPE_BREDR20, id);
		if (!controller) return fail("could not create controller");
		const uint8_t addr[] = {uint8_t(id), uint8_t(id >> 8), uint8_t(id >> 16), 0x57, 0x60, 0};
		btdev_set_bdaddr(controller, addr);
		constexpr uint8_t phone_class[] = {CMD, 0x24, 12, 3, 4, 2, 0x40};
		btdev_receive_h4(controller, phone_class, sizeof phone_class);
		btdev_set_send_handler(controller, send_h4, this);
		reply({});
	}

	static uint16_t opcode(Bytes b) { return b[2] | b[3] << 8; }

	void transmit(std::span<uint8_t> b)
	{
		if (b.empty()) return reset();
		trace('<', b);
		if (!controller || b[1] != 0) return fail("missing reset or invalid CBUS prefix");
		if (b[0] == CMD && b.size() == 5u + b[4])
		{
			uint16_t op = opcode(b);
			Bytes local;
			switch (op)
			{
			case 0x1001: local = VERSION; break;
			case 0x1003: local = FEATURES; break;
			case 0x1005: local = BUFFERS; break;
			}
			if (!local.empty() && b[4] == 0)
			{
				Packet result{EVT, 0, 14, uint8_t(4 + local.size()), 1, b[2], b[3], 0};
				result.insert(result.end(), local.begin(), local.end());
				return reply(result);
			}
			int len = bluez_length(op);
			if (len < 0) return reply(Packet{EVT, 0, 14, 4, 1, b[2], b[3], 1});
			if (b[4] != len) return fail("wrong command size");
			if (op == 0x0803 || op == 0x0804) return reply(Packet{EVT, 0, 15, 4, 0x0c, 1, b[2], b[3]});
			if (op == 0x080d) return reply(Packet{EVT, 0, 14, 6, 1, b[2], b[3], 0, b[5], b[6]});
		}
		else if (b[0] != ACL || b.size() < 6 || b.size() != 6u + b[4] + (b[5] << 8))
		{
			return fail("invalid HCI packet");
		}
		if (b[0] == ACL) disconnect_after = Clock::now() + UART_FRAME_TIME;
		b[1] = b[0];
		btdev_receive_h4(controller, b.data() + 1, b.size() - 1);
	}

	void read_input(Phone *relay)
	{
		uint8_t bytes[4096];
		auto n = read(fd, bytes, sizeof bytes);
		if (n < 0 && (errno == EAGAIN || errno == EINTR)) return;
		if (n <= 0) return fail(n ? strerror(errno) : "disconnected");
		if (relay) return relay->queue({bytes, size_t(n)});
		in.insert(in.end(), bytes, bytes + n);
	}

	void dispatch()
	{
		std::span<uint8_t> data(in);
		while (data.size() >= 2 && !failed)
		{
			size_t len = (data[0] << 8) | data[1];
			if (len > MAX_PACKET || (len && len < 5)) return fail("invalid CBUS length");
			if (data.size() < len + 2) break;
			auto packet = data.subspan(2, len);
			// BlueZ disconnects both ends immediately. Let the other QD
			// consume the last ACL packet before processing HCI Disconnect.
			if (len && packet[0] == CMD && opcode(packet) == 0x0406 && Clock::now() < disconnect_after) break;
			transmit(packet);
			data = data.subspan(len + 2);
		}
		in.erase(in.begin(), in.end() - data.size());
	}

	void flush()
	{
		if (out.empty() || failed) return;
		auto n = write(fd, out.data(), out.size());
		if (n > 0)
			out.erase(out.begin(), out.begin() + n);
		else if (n < 0 && errno != EAGAIN && errno != EINTR)
			fail(strerror(errno));
	}
};

static int network(bool host, const std::string &name, int port)
{
	addrinfo hints{}, *list = nullptr;
	hints.ai_family = AF_INET;
	hints.ai_socktype = SOCK_STREAM;
	if (host) hints.ai_flags = AI_NUMERICHOST;
	if (name.empty() || getaddrinfo(name.c_str(), nullptr, &hints, &list)) throw std::runtime_error("CHECK IP OR DOMAIN");
	auto addr = *reinterpret_cast<sockaddr_in *>(list->ai_addr);
	freeaddrinfo(list);
	if (addr.sin_addr.s_addr == INADDR_ANY) throw std::runtime_error("USE A SPECIFIC IP");
	addr.sin_port = htons(port);
	int net = check(socket(AF_INET, SOCK_STREAM, 0), "socket");
	auto *sa = reinterpret_cast<sockaddr *>(&addr);
	try
	{
		if (host)
		{
			int yes = 1;
			check(setsockopt(net, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof yes), "SO_REUSEADDR");
			check(bind(net, sa, sizeof addr), "bind");
			check(listen(net, MAX_CLIENTS), "listen");
			nonblocking(net);
		}
		else
		{
			tcp_options(net);
			if (connect(net, sa, sizeof addr) < 0)
			{
				pollfd conn{net, POLLOUT, 0};
				if (errno != EINPROGRESS || poll(&conn, 1, 5000) <= 0) throw std::runtime_error("CANNOT CONNECT");
				int error;
				socklen_t len = sizeof error;
				check(getsockopt(net, SOL_SOCKET, SO_ERROR, &error, &len), "SO_ERROR");
				if (error) throw std::runtime_error("CANNOT CONNECT");
			}
		}
	}
	catch (...)
	{
		close(net);
		throw;
	}
	return net;
}

static int run(bool host, int net, Serial &uart, bool managed)
{
	std::list<Phone> players;
	unsigned next = 1;
	players.emplace_back(uart.fd, next++);
	if (!host) players.emplace_back(net, next++);
	auto tick = Clock::now();
	auto next_check = tick;
	while (!stopped)
	{
		if (managed && Clock::now() >= next_check)
		{
			if (!requested(uart.fd) || !loaded()) return 0;
			next_check = Clock::now() + 100ms;
		}
		pollfd fds[MAX_CLIENTS + 1]{{host ? net : -1, POLLIN, 0}};
		size_t count = 1;
		for (auto &p : players)
		{
			fds[count++] = {p.fd, short(POLLIN | (p.out.empty() ? 0 : POLLOUT)), 0};
		}
		int timeout = std::chrono::ceil<std::chrono::milliseconds>(tick - Clock::now()).count();
		if (poll(fds, count, host ? std::max(0, timeout) : 100) < 0)
		{
			if (errno == EINTR) continue;
			check(-1, "poll");
		}
		size_t i = 1;
		for (auto &p : players)
		{
			auto events = fds[i++].revents;
			if (events & POLLIN)
			{
				Phone *other = &p == &players.front() ? &players.back() : &players.front();
				p.read_input(host ? nullptr : other);
			}
			if (!p.in.empty()) p.dispatch();
			if (events & (POLLERR | POLLHUP | POLLNVAL)) p.fail("connection closed");
		}
		auto now = Clock::now();
		if (host && now >= tick) bluez_tick(now);
		for (auto &p : players) p.flush();
		if (now >= tick) tick = now + 5ms;
		if (players.front().failed || (!host && players.back().failed)) return 1;
		players.remove_if([](const Phone &p) { return p.failed; });

		if (fds[0].revents & POLLIN)
		{
			int fd = accept(net, nullptr, nullptr);
			if (fd < 0 && (errno == EINTR || errno == EAGAIN || errno == ECONNABORTED)) continue;
			check(fd, "accept");
			if (players.size() == MAX_CLIENTS)
			{
				close(fd);
			}
			else
			{
				tcp_options(fd);
				players.emplace_back(fd, next++);
			}
		}
	}
	return 0;
}

static std::vector<std::string> local_addresses()
{
	std::vector<std::string> result;
	ifaddrs *interfaces;
	if (getifaddrs(&interfaces) == 0)
	{
		for (auto *it = interfaces; it; it = it->ifa_next)
		{
			if (!it->ifa_addr || it->ifa_addr->sa_family != AF_INET || !(it->ifa_flags & IFF_UP) || (it->ifa_flags & IFF_LOOPBACK))
				continue;
			auto *addr = reinterpret_cast<sockaddr_in *>(it->ifa_addr);
			auto ip4 = ntohl(addr->sin_addr.s_addr);
			if (!ip4 || (ip4 >> 24) == 127) continue;
			char ip[INET_ADDRSTRLEN];
			if (inet_ntop(AF_INET, &addr->sin_addr, ip, sizeof ip) && std::ranges::find(result, ip) == result.end())
				result.emplace_back(ip);
		}
		freeifaddrs(interfaces);
	}
	return result;
}

struct Display
{
	int fd;
	setup::Bitmap last{};
	bool first = true;

	void send(Bytes data)
	{
		while (!data.empty())
		{
			pollfd p{fd, POLLOUT, 0};
			if (stopped || poll(&p, 1, 1000) < 1 || !(p.revents & POLLOUT)) throw std::runtime_error("No UART flow control");
			int n = check(write(fd, data.data(), data.size()), "send screen");
			data = data.subspan(n);
		}
	}

	void command(uint8_t byte) { send({&byte, 1}); }

	void show(const setup::Screen &screen)
	{
		for (size_t i = 0; i < last.size(); ++i)
		{
			if (first || screen.pixels[i] != last[i])
			{
				command(0x80 + i);
				send(screen.pixels[i]);
				last[i] = screen.pixels[i];
			}
		}
		command(0xf1);
		first = false;
	}

	int read_key(int timeout)
	{
		pollfd p{fd, POLLIN, 0};
		if (!check(poll(&p, 1, timeout), "read keyboard")) return -1;
		uint8_t byte;
		if (read(fd, &byte, 1) != 1) throw std::runtime_error("UART closed");
		return byte;
	}
};

static int automatic(const char *tty, int port)
{
	using namespace setup;
	Serial uart(tty);
	Display screen{uart.fd};
	bool managed = !strcmp(tty, UART);
	fprintf(stderr, "UART %s ready for setup\n", tty);
	int request;
	do
	{
		if (stopped) return 0;
		request = screen.read_key(-1);
	} while ((request != 0xf8 && request != 0xf9) || (managed && !requested(uart.fd)));
	const bool host = request == 0xf8;
	auto addresses = host ? local_addresses() : std::vector<std::string>{};
	size_t which = 0;
	Editor editor;

	auto paint = [&](const std::string &message)
	{
		Screen ui;
		if (host)
		{
			ui.center(0, "YOUR ADDRESS");
			if (addresses.empty())
			{
				ui.center(4, "NO NETWORK");
			}
			else
			{
				ui.center(4, "< " + addresses[which] + " >");
				ui.center(6, "TCP PORT " + std::to_string(port));
				ui.center(14, "ENTER/A CONFIRM");
			}
			ui.center(15, "ESC/B CANCEL");
		}
		else
		{
			editor.draw(ui);
		}
		ui.center(13, message);
		screen.show(ui);
	};
	paint("");
	while (!stopped)
	{
		int raw = screen.read_key(500);
		if (managed && (!requested(uart.fd) || !loaded())) return 0;
		if (raw < 0)
		{
			screen.command(0xf4);
			continue;
		}
		int key = decode(raw);
		if (!key) continue;
		bool confirm = false;
		if (host)
		{
			if (key == BACK) key = CANCEL;
			if (!addresses.empty())
			{
				if (key == LEFT) which = (which + addresses.size() - 1) % addresses.size();
				if (key == RIGHT) which = (which + 1) % addresses.size();
				confirm = key == OK || key == SELECT || key == START;
			}
		}
		else
		{
			key = editor.edit(key);
			confirm = key == OK;
		}
		if (key == CANCEL)
		{
			screen.command(0xf3);
			return 0;
		}
		if (!confirm)
		{
			paint("");
			continue;
		}

		const auto &address = host ? addresses[which] : editor.address;
		paint(host ? "STARTING..." : "CONNECTING...");
		int net;
		try
		{
			std::packaged_task<decltype(network)> task(network);
			auto result = task.get_future();
			std::thread(std::move(task), host, address, port).detach();
			while (result.wait_for(20ms) != std::future_status::ready)
			{
				int input = screen.read_key(200);
				if (stopped || (managed && !requested(uart.fd))) return 0;
				if (input >= 0 && decode(input) == CANCEL)
				{
					screen.command(0xf3);
					return 0;
				}
				if (input < 0) screen.command(0xf4);
			}
			net = result.get();
		}
		catch (const std::system_error &e)
		{
			fprintf(stderr, "Network: %s\n", e.what());
			paint(host ? "CANNOT HOST" : "CANNOT CONNECT");
			continue;
		}
		catch (const std::runtime_error &e)
		{
			paint(e.what());
			continue;
		}
		if (stopped || (managed && (!requested(uart.fd) || !loaded())))
		{
			close(net);
			return 0;
		}
		fprintf(stderr, "%s %s:%d\n", host ? "Hosting on" : "Joined", address.c_str(), port);
		screen.command(0xf2);
		check(tcdrain(uart.fd), "finish setup");
		usleep(10000);
		check(tcflush(uart.fd, TCIFLUSH), "discard setup keys");
		fprintf(stderr, "UART ready for CBUS\n");
		int status = run(host, net, uart, managed);
		if (managed && status)
		{
			int dtr = TIOCM_DTR;
			ioctl(uart.fd, TIOCMBIC, &dtr);
			while (!stopped && requested(uart.fd) && loaded()) usleep(100000);
		}
		return status;
	}
	return 0;
}

int main(int argc, char **argv)
try
{
	const char *tty = UART;
	int flag;
	while ((flag = getopt(argc, argv, "t:vh")) != -1)
	{
		if (flag == 't')
			tty = optarg;
		else if (flag == 'v')
			verbose = true;
		else
		{
			fprintf(stderr, "Usage: ngage-bt [-v] [-t TTY] [PORT]\n");
			return flag == 'h' ? 0 : 2;
		}
	}
	int n = argc - optind;
	auto args = argv + optind;
	signal(SIGPIPE, SIG_IGN);
	for (int sig : {SIGINT, SIGTERM, SIGHUP}) signal(sig, [](int) { stopped = 1; });
	if (n > 1) throw std::runtime_error("Expected at most one TCP port");
	char *end = nullptr;
	long port = n ? strtol(args[0], &end, 10) : 6405;
	if ((end && *end) || port < 1 || port > 65535) throw std::runtime_error("Invalid TCP port");
	return automatic(tty, port);
}
catch (const std::exception &error)
{
	if (stopped) return 0;
	fprintf(stderr, "ngage-bt: %s\n", error.what());
	return 1;
}
