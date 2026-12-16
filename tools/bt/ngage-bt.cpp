// SPDX-License-Identifier: GPL-2.0-or-later
// N-Gage QD CBUS over the MiSTer UART and trusted TCP connections.
// One event loop owns every RootCanal controller. See docs/BLUETOOTH.md.
#include "model/controller/ffi.h"

#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/tcp.h>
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
#include <deque>
#include <fstream>
#include <list>
#include <span>
#include <string>
#include <system_error>
#include <vector>

using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
using Bytes = std::span<const uint8_t>;
using Packet = std::vector<uint8_t>;
constexpr size_t MAX_PACKET = 520, MAX_CLIENTS = 8;
constexpr uint8_t CMD = 1, ACL = 2, EVT = 4, BR_EDR = 1;
constexpr uint8_t VERSION[] = {1, 0, 0, 1, 1, 0, 0, 0};
constexpr uint8_t FEATURES[] = {0xff, 0xff, 0x0f, 0, 0, 0, 0, 0};
constexpr uint8_t BUFFERS[] = {0x53, 1, 0x40, 8, 0, 8, 0};
static volatile sig_atomic_t stopped;
static bool verbose;

static int check(int result, const char* what) {
    if (result < 0)
        throw std::system_error(errno, std::generic_category(), what);
    return result;
}

static void nonblocking(int fd) {
    check(fcntl(fd, F_SETFL, check(fcntl(fd, F_GETFL), "get flags") | O_NONBLOCK), "set flags");
}

static void tcp_options(int fd) {
    int yes = 1;
    check(setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof yes), "TCP_NODELAY");
    nonblocking(fd);
}

struct Serial {
    int fd;
    termios saved{};

    explicit Serial(const char* path) {
        if (!strcmp(path, "/dev/ttyS1")) {
            std::string name;
            std::ifstream("/tmp/RBFNAME") >> name;
            if (name != "NGage")
                throw std::runtime_error("Load the NGage core first");
            if (access("/tmp/uartmode1", F_OK) == 0 || access("/tmp/uartmode2", F_OK) == 0 ||
                access("/tmp/uartmode3", F_OK) == 0)
                throw std::runtime_error("Turn off MiSTer's other UART services first");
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

    ~Serial() {
        tcsetattr(fd, TCSANOW, &saved);
        close(fd);
    }
};

struct Phone {
    int fd;
    unsigned id;
    std::list<Phone>& peers;
    void* controller = nullptr;
    Packet in, out;
    std::deque<Packet> air;
    bool failed = false, resetting = false;

    Phone(int fd, unsigned id, std::list<Phone>& peers) : fd(fd), id(id), peers(peers) {}
    Phone(const Phone&) = delete;
    ~Phone() {
        if (controller)
            ffi_controller_delete(controller);
        // The local UART belongs to Serial.
        if (id != 1)
            close(fd);
    }

    void fail(const char* why) {
        if (!failed)
            fprintf(stderr, "Player %u: %s\n", id, why);
        failed = true;
    }

    void trace(char direction, Bytes packet) const {
        if (!verbose || packet.empty())
            return;
        fprintf(stderr, "Player %u HCI%c", id, direction);
        for (auto b : packet)
            fprintf(stderr, " %02x", b);
        fputc('\n', stderr);
    }

    void queue(Bytes bytes) {
        if (out.size() + bytes.size() > 65536)
            return fail("output queue full");
        out.insert(out.end(), bytes.begin(), bytes.end());
    }

    void reply(Bytes packet) {
        trace('>', packet);
        if (packet.size() > MAX_PACKET)
            return fail("controller reply too large");
        out.push_back(packet.size() >> 8);
        out.push_back(packet.size() & 255);
        queue(packet);
    }

    static void hci(void* cookie, int kind, const uint8_t* p, size_t len) {
        auto& phone = *static_cast<Phone*>(cookie);
        if (phone.resetting || (kind != ACL && kind != EVT))
            return;
        Packet b{uint8_t(kind), 0};
        b.insert(b.end(), p, p + len);
        // Keep the peer's advertised capabilities consistent with the QD.
        if (kind == EVT && len == 10 && p[0] == 0x0c && p[2] == 0)
            memcpy(b.data() + 7, VERSION + 3, 5);
        if (kind == EVT && len == 13 && p[0] == 0x0b && p[2] == 0)
            memcpy(b.data() + 7, FEATURES, 8);
        phone.reply(b);
    }

    static void radio(void* cookie, const uint8_t* p, size_t len, int phy, int) {
        auto* sender = static_cast<Phone*>(cookie);
        if (phy != BR_EDR)
            return;
        for (auto& other : sender->peers) {
            if (&other == sender || !other.controller || other.failed)
                continue;
            // Don't reenter a controller from within a native callback.
            if (other.air.size() >= 512)
                other.fail("radio queue full");
            else
                other.air.emplace_back(p, p + len);
        }
    }

    static void invalid(void* cookie, int, const char* message, const uint8_t*, size_t) {
        static_cast<Phone*>(cookie)->fail(message);
    }

    void reset() {
        air.clear();
        if (controller)
            ffi_controller_delete(controller);
        const uint8_t address[] = {uint8_t(id), uint8_t(id >> 8), uint8_t(id >> 16), 0x57, 0x60, 0};
        constexpr uint8_t config[] = {0x20, 0}; // Controller.strict = false
        constexpr uint8_t reset_cmd[] = {3, 12, 0};
        constexpr uint8_t phone_class[] = {0x24, 12, 3, 4, 2, 0x40};
        controller = ffi_controller_new(address, hci, radio, invalid, nullptr, this, config, sizeof config);
        if (!controller)
            return fail("could not create controller");
        resetting = true;
        ffi_controller_receive_hci(controller, CMD, reset_cmd, sizeof reset_cmd);
        ffi_controller_receive_hci(controller, CMD, phone_class, sizeof phone_class);
        resetting = false;
        reply({});
        fprintf(stderr, "Player %u ready\n", id);
    }

    // The length and prefix are checked before handing a packet to RootCanal.
    void transmit(Bytes b) {
        if (b.empty())
            return reset();
        trace('<', b);
        if (!controller || b[1] != 0)
            return fail("missing reset or invalid CBUS prefix");
        if (b[0] == CMD && b.size() == 5u + b[4]) {
            Bytes local;
            switch (b[2] | b[3] << 8) {
            case 0x1001: local = VERSION; break;
            case 0x1003: local = FEATURES; break;
            case 0x1005: local = BUFFERS; break;
            }
            if (!local.empty() && b[4] == 0) {
                Packet result{EVT, 0, 14, uint8_t(4 + local.size()), 1, b[2], b[3], 0};
                result.insert(result.end(), local.begin(), local.end());
                return reply(result);
            }
        } else if (b[0] != ACL || b.size() < 6 || b.size() != 6u + b[4] + (b[5] << 8)) {
            return fail("invalid HCI packet");
        }
        ffi_controller_receive_hci(controller, b[0], b.data() + 2, b.size() - 2);
    }

    void read_input(Phone* relay) {
        uint8_t bytes[4096];
        auto n = read(fd, bytes, sizeof bytes);
        if (n < 0 && (errno == EAGAIN || errno == EINTR))
            return;
        if (n <= 0)
            return fail(n ? strerror(errno) : "disconnected");
        if (relay)
            return relay->queue({bytes, size_t(n)});
        in.insert(in.end(), bytes, bytes + n);
        Bytes data(in);
        while (data.size() >= 2 && !failed) {
            size_t len = (data[0] << 8) | data[1];
            if (len > MAX_PACKET || (len && len < 5))
                return fail("invalid CBUS length");
            if (data.size() < len + 2)
                break;
            transmit(data.subspan(2, len));
            data = data.subspan(len + 2);
        }
        in.erase(in.begin(), in.end() - data.size());
    }

    void flush() {
        if (out.empty() || failed)
            return;
        auto n = write(fd, out.data(), out.size());
        if (n > 0)
            out.erase(out.begin(), out.begin() + n);
        else if (n < 0 && errno != EAGAIN && errno != EINTR)
            fail(strerror(errno));
    }
};

static int run(bool host, const char* ip, int port, const char* tty) {
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    if (inet_pton(AF_INET, ip, &addr.sin_addr) != 1 || addr.sin_addr.s_addr == INADDR_ANY)
        throw std::runtime_error("Use one specific IPv4 address on a trusted network");

    int net = check(socket(AF_INET, SOCK_STREAM, 0), "socket");
    auto* sa = reinterpret_cast<sockaddr*>(&addr);
    if (host) {
        int yes = 1;
        check(setsockopt(net, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof yes), "SO_REUSEADDR");
        check(bind(net, sa, sizeof addr), "bind");
        check(listen(net, MAX_CLIENTS), "listen");
        nonblocking(net);
    } else {
        check(connect(net, sa, sizeof addr), "connect");
        tcp_options(net);
    }

    Serial uart(tty);
    std::list<Phone> players;
    unsigned next = 1;
    players.emplace_back(uart.fd, next++, players);
    if (!host)
        players.emplace_back(net, next++, players);
    fprintf(stderr, "%s %s:%d, UART %s. Select Serial bridge and reset the QD.\n",
            host ? "Hosting on" : "Joined", ip, port, tty);

    auto tick = Clock::now();
    while (!stopped) {
        pollfd fds[MAX_CLIENTS + 1]{{host ? net : -1, POLLIN, 0}};
        size_t count = 1;
        bool pending = false;
        for (auto& p : players) {
            fds[count++] = {p.fd, short(POLLIN | (p.out.empty() ? 0 : POLLOUT)), 0};
            pending |= !p.air.empty();
        }
        // Wake for a 5 ms controller tick even with no HCI traffic.
        int timeout = std::chrono::ceil<std::chrono::milliseconds>(tick - Clock::now()).count();
        if (poll(fds, count, host ? (pending ? 0 : std::max(0, timeout)) : 1000) < 0) {
            if (errno == EINTR)
                continue;
            check(-1, "poll");
        }
        size_t i = 1;
        for (auto& p : players) {
            auto events = fds[i++].revents;
            if (events & POLLIN) {
                Phone* other = &p == &players.front() ? &players.back() : &players.front();
                p.read_input(host ? nullptr : other);
            }
            if (events & (POLLERR | POLLHUP | POLLNVAL))
                p.fail("connection closed");
        }
        auto now = Clock::now();
        for (auto& p : players) {
            if (!p.failed && p.controller && now >= tick)
                ffi_controller_tick(p.controller);
            while (!p.failed && !p.air.empty()) {
                auto& b = p.air.front();
                ffi_controller_receive_ll(p.controller, b.data(), b.size(), BR_EDR, -45);
                p.air.pop_front();
            }
            p.flush();
        }
        if (now >= tick)
            tick = now + 5ms;
        if (players.front().failed || (!host && players.back().failed))
            return 1;
        players.remove_if([](const Phone& p) { return p.failed; });

        if (fds[0].revents & POLLIN) {
            int fd = accept(net, nullptr, nullptr);
            if (fd < 0 && (errno == EINTR || errno == EAGAIN || errno == ECONNABORTED))
                continue;
            check(fd, "accept");
            if (players.size() == MAX_CLIENTS) {
                close(fd);
            } else {
                tcp_options(fd);
                players.emplace_back(fd, next++, players);
            }
        }
    }
    return 0;
}

int main(int argc, char** argv) try {
    const char* tty = "/dev/ttyS1";
    int flag;
    while ((flag = getopt(argc, argv, "t:vh")) != -1) {
        if (flag == 't')
            tty = optarg;
        else if (flag == 'v')
            verbose = true;
        else {
            fprintf(stderr, "Usage: ngage-bt [-v] [-t /dev/ttyS1] host [IP [PORT]] | join IP [PORT]\n"
                            "Default 127.0.0.1:6405. Trusted network or private tunnel only.\n");
            return flag == 'h' ? 0 : 2;
        }
    }
    int n = argc - optind;
    auto args = argv + optind;
    bool host = n && !strcmp(args[0], "host");
    if ((!host && (n < 2 || strcmp(args[0], "join"))) || n > 3)
        throw std::runtime_error("Expected host [IP [PORT]] or join IP [PORT]. Try -h");
    char* end = nullptr;
    long port = n == 3 ? strtol(args[2], &end, 10) : 6405;
    if ((end && *end) || port < 1 || port > 65535)
        throw std::runtime_error("Invalid TCP port");
    signal(SIGPIPE, SIG_IGN);
    for (int sig : {SIGINT, SIGTERM, SIGHUP})
        signal(sig, [](int) { stopped = 1; });
    ffi_set_log_callback([](int level, const char* file, int line, const char* message) {
        if (level >= 2)
            fprintf(stderr, "%s:%d %s\n", file, line, message);
    });
    return run(host, n >= 2 ? args[1] : "127.0.0.1", port, tty);
} catch (const std::exception& error) {
    fprintf(stderr, "ngage-bt: %s\n", error.what());
    return 1;
}
