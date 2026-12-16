// SPDX-License-Identifier: GPL-2.0-or-later
// N-Gage QD CBUS over the MiSTer UART and trusted TCP connections.
// One event loop owns every RootCanal controller. See docs/BLUETOOTH.md.
#include "model/controller/ffi.h"
#include "screen.h"

#include <arpa/inet.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netdb.h>
#include <netinet/tcp.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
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

static constexpr auto UART = "/dev/ttyS1";

static bool loaded() {
    std::string name;
    std::ifstream("/tmp/RBFNAME") >> name;
    return name == "NGage";
}

// The FPGA drives active-low DTR through the HPS UART's DSR pin for
// exactly one setup + game. It releases it on Disconnect or core exit.
static bool requested(int fd) {
    int pins = 0;
    return ioctl(fd, TIOCMGET, &pins) == 0 && (pins & TIOCM_DSR);
}

static bool uart_service() {
    for (int i = 1; i <= 6; ++i)
        if (!access(("/tmp/uartmode" + std::to_string(i)).c_str(), F_OK)) return true;
    return false;
}

struct Serial {
    int fd;
    termios saved{};

    explicit Serial(const char* path) {
        if (!strcmp(path, UART)) {
            if (!loaded())
                throw std::runtime_error("Load the NGage core first");
            if (uart_service())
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

// One IPv4 endpoint, also used by the manual command line. Never bind
// all interfaces. A failed join must return control to the address editor.
static int network(bool host, const std::string& name, int port) {
    addrinfo hints{}, *list = nullptr;
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    if (host) hints.ai_flags = AI_NUMERICHOST;
    if (name.empty() || getaddrinfo(name.c_str(), nullptr, &hints, &list))
        throw std::runtime_error("CHECK IP OR DOMAIN");
    auto addr = *reinterpret_cast<sockaddr_in*>(list->ai_addr);
    freeaddrinfo(list);
    if (addr.sin_addr.s_addr == INADDR_ANY)
        throw std::runtime_error("USE A SPECIFIC IP");
    addr.sin_port = htons(port);
    int net = check(socket(AF_INET, SOCK_STREAM, 0), "socket");
    auto* sa = reinterpret_cast<sockaddr*>(&addr);
    try {
        if (host) {
            int yes = 1;
            check(setsockopt(net, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof yes), "SO_REUSEADDR");
            check(bind(net, sa, sizeof addr), "bind");
            check(listen(net, MAX_CLIENTS), "listen");
            nonblocking(net);
        } else {
            tcp_options(net);
            if (connect(net, sa, sizeof addr) < 0) {
                pollfd conn{net, POLLOUT, 0};
                if (errno != EINPROGRESS || poll(&conn, 1, 5000) <= 0)
                    throw std::runtime_error("CANNOT CONNECT");
                int error;
                socklen_t len = sizeof error;
                check(getsockopt(net, SOL_SOCKET, SO_ERROR, &error, &len), "SO_ERROR");
                if (error) throw std::runtime_error("CANNOT CONNECT");
            }
        }
    } catch (...) {
        close(net);
        throw;
    }
    return net;
}

static int run(bool host, int net, Serial& uart, bool managed) {
    std::list<Phone> players;
    unsigned next = 1;
    players.emplace_back(uart.fd, next++, players);
    if (!host)
        players.emplace_back(net, next++, players);
    auto tick = Clock::now();
    auto next_check = tick;
    while (!stopped) {
        if (managed && Clock::now() >= next_check) {
            if (!requested(uart.fd) || !loaded()) return 0;
            next_check = Clock::now() + 100ms;
        }
        pollfd fds[MAX_CLIENTS + 1]{{host ? net : -1, POLLIN, 0}};
        size_t count = 1;
        bool pending = false;
        for (auto& p : players) {
            fds[count++] = {p.fd, short(POLLIN | (p.out.empty() ? 0 : POLLOUT)), 0};
            pending |= !p.air.empty();
        }
        // Wake for a 5 ms controller tick even with no HCI traffic.
        int timeout = std::chrono::ceil<std::chrono::milliseconds>(tick - Clock::now()).count();
        if (poll(fds, count, host ? (pending ? 0 : std::max(0, timeout)) : 100) < 0) {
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

// The loopback entry is also useful for a private SSH forward. Keep
// the interface selection explicit on boards with both Wi-Fi and LAN.
static std::vector<std::string> local_addresses() {
    std::vector<std::string> result;
    ifaddrs* interfaces;
    if (getifaddrs(&interfaces) == 0) {
        for (auto* it = interfaces; it; it = it->ifa_next) {
            if (!it->ifa_addr || it->ifa_addr->sa_family != AF_INET ||
                !(it->ifa_flags & IFF_UP) || (it->ifa_flags & IFF_LOOPBACK))
                continue;
            auto* addr = reinterpret_cast<sockaddr_in*>(it->ifa_addr);
            char ip[INET_ADDRSTRLEN];
            if (inet_ntop(AF_INET, &addr->sin_addr, ip, sizeof ip)) result.emplace_back(ip);
        }
        freeifaddrs(interfaces);
    }
    result.emplace_back("127.0.0.1");
    return result;
}

struct Display {
    int fd;
    setup::Bitmap last{};
    bool first = true;

    void send(Bytes data) {
        while (!data.empty()) {
            pollfd p{fd, POLLOUT, 0};
            if (stopped || poll(&p, 1, 1000) < 1 || !(p.revents & POLLOUT))
                throw std::runtime_error("No UART flow control");
            int n = check(write(fd, data.data(), data.size()), "send screen");
            data = data.subspan(n);
        }
    }

    void command(uint8_t byte) { send({&byte, 1}); }

    void show(const setup::Screen& screen) {
        for (size_t i = 0; i < last.size(); ++i) {
            if (first || screen.pixels[i] != last[i]) {
                command(0x80 + i);
                send(screen.pixels[i]);
                last[i] = screen.pixels[i];
            }
        }
        command(0xf1);
        first = false;
    }

    int read_key(int timeout) {
        pollfd p{fd, POLLIN, 0};
        if (!check(poll(&p, 1, timeout), "read keyboard")) return -1;
        uint8_t byte;
        if (read(fd, &byte, 1) != 1) throw std::runtime_error("UART closed");
        return byte;
    }
};

static int automatic(const char* tty, int port) {
    using namespace setup;
    Serial uart(tty);
    Display screen{uart.fd};
    bool managed = !strcmp(tty, UART);
    fprintf(stderr, "UART %s ready for setup\n", tty);
    int request = screen.read_key(1200);
    if (request != 0xf8 && request != 0xf9) return 1;
    const bool host = request == 0xf8;
    auto addresses = local_addresses();
    size_t which = 0;
    Editor editor;

    auto paint = [&](const std::string& message) {
        Screen ui;
        if (host) {
            ui.center(0, "HOST GAME");
            if (addresses[which] == "127.0.0.1") {
                ui.center(2, "LOCAL ONLY");
                ui.center(3, "FOR SSH FORWARDING");
            } else {
                ui.center(2, "GIVE YOUR FRIEND");
                ui.center(3, "THIS ADDRESS");
            }
            ui.center(5, addresses[which]);
            if (addresses.size() > 1) ui.center(6, "< CHANGE IP >");
            ui.center(8, "TCP " + std::to_string(port));
            ui.center(10, "TRUSTED LAN OR VPN");
            ui.center(11, "ONLY");
            ui.center(14, "ENTER / A  HOST");
            ui.center(15, "ESC / B  CANCEL");
        } else {
            editor.draw(ui);
        }
        ui.center(13, message);
        screen.show(ui);
    };
    paint("");
    while (!stopped) {
        int raw = screen.read_key(500);
        if (managed && (!requested(uart.fd) || !loaded())) return 0;
        if (raw < 0) {
            screen.command(0xf4);
            continue;
        }
        int key = decode(raw);
        if (!key) continue;
        bool confirm = false;
        if (host) {
            if (key == LEFT || key == UP) which = (which + addresses.size() - 1) % addresses.size();
            if (key == RIGHT || key == DOWN) which = (which + 1) % addresses.size();
            if (key == BACK) key = CANCEL;
            confirm = key == OK || key == SELECT || key == START;
        } else {
            key = editor.edit(key);
            confirm = key == OK;
        }
        if (key == CANCEL) {
            screen.command(0xf3);
            return 0;
        }
        if (!confirm) {
            paint("");
            continue;
        }

        const auto& address = host ? addresses[which] : editor.address;
        paint(host ? "STARTING..." : "CONNECTING...");
        int net;
        try {
            // DNS and TCP timeouts can outlast the setup watchdog. Keep
            // the screen alive and accept Cancel while the resolver waits.
            // This process handles one session. Give the thread its own
            // arguments so Cancel can exit and release the UART immediately,
            // even when getaddrinfo is still waiting for DNS.
            std::packaged_task task(network);
            auto result = task.get_future();
            std::thread(std::move(task), host, address, port).detach();
            while (result.wait_for(20ms) != std::future_status::ready) {
                int input = screen.read_key(200);
                if (stopped || (managed && !requested(uart.fd))) return 0;
                if (input >= 0 && decode(input) == CANCEL) {
                    screen.command(0xf3);
                    return 0;
                }
                if (input < 0) screen.command(0xf4);
            }
            net = result.get();
        } catch (const std::system_error& e) {
            fprintf(stderr, "Network: %s\n", e.what());
            paint(host ? "CANNOT HOST" : "CANNOT CONNECT");
            continue;
        } catch (const std::runtime_error& e) {
            paint(e.what());
            continue;
        }
        if (stopped || (managed && (!requested(uart.fd) || !loaded()))) {
            close(net);
            return 0;
        }
        fprintf(stderr, "%s %s:%d\n", host ? "Hosting on" : "Joined", address.c_str(), port);
        // After F2 the UART switches exclusively to length-prefixed CBUS.
        // Drain the last setup keys before the phone initializes Bluetooth.
        screen.command(0xf2);
        check(tcdrain(uart.fd), "finish setup");
        usleep(10000);
        check(tcflush(uart.fd, TCIFLUSH), "discard setup keys");
        fprintf(stderr, "UART ready for CBUS\n");
        return run(host, net, uart, managed);
    }
    return 0;
}

// The boot entry runs only if this file is installed. The supervisor never
// holds the UART across core changes. MiSTer's uartmode may terminate any
// process using it, so each request gets its own short-lived worker.
static constexpr auto binary = "/media/fat/games/NGage/ngage-bt";
static constexpr auto startup = "/media/fat/linux/user-startup.sh";
static constexpr auto hook =
    "if [ \"$1\" != stop ] && [ -x /media/fat/games/NGage/ngage-bt ]; then "
    "/media/fat/games/NGage/ngage-bt start; fi # NGage Bluetooth";

static void install() {
    if (access(binary, X_OK)) throw std::runtime_error("Copy ngage-bt to games/NGage first");
    int fd = check(open(startup, O_RDWR | O_CREAT | O_APPEND | O_NOFOLLOW, 0755), startup);
    check(flock(fd, LOCK_EX), "lock startup file");
    std::ifstream file(startup);
    std::string line;
    while (std::getline(file, line)) {
        if (line == hook) {
            close(fd);
            return;
        }
    }
    if (!file.eof()) throw std::runtime_error("Cannot read user-startup.sh");
    std::string append = check(lseek(fd, 0, SEEK_END), "startup size") == 0 ? "#!/bin/sh\n" : "\n";
    append += std::string(hook) + "\n";
    if (write(fd, append.data(), append.size()) != ssize_t(append.size()))
        throw std::runtime_error("Cannot append to user-startup.sh");
    check(fsync(fd), "sync startup file");
    close(fd);
}

static bool wants_bridge() {
    if (!loaded() || uart_service()) return false;
    // Opening ttyS1, even briefly, asserts Linux's DTR. That can look
    // like a new carrier after a lost link. Read the modem pins passively.
    std::ifstream ports("/proc/tty/driver/serial");
    std::string line;
    while (std::getline(ports, line))
        if (line.starts_with("1:")) return line.find("DSR") != std::string::npos;
    return false;
}

static int start() {
    int lock = check(open("/tmp/ngage-bt.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0600), "lock");
    if (flock(lock, LOCK_EX | LOCK_NB)) {
        if (errno == EWOULDBLOCK) return 0;
        check(-1, "lock");
    }
    if (access(binary, X_OK)) return 0;
    check(daemon(0, 0), "start supervisor");
    if (!freopen("/tmp/ngage-bt.log", "w", stderr)) return 1;
    setvbuf(stderr, nullptr, _IOLBF, 0);
    bool handled = false;
    while (!stopped && !access(binary, X_OK)) {
        if (!wants_bridge()) {
            handled = false;
        } else if (!handled) {
            handled = true;
            pid_t child = check(fork(), "start bridge");
            if (child == 0) {
                close(lock);
                return automatic(UART, 6405);
            }
            while (waitpid(child, nullptr, WNOHANG) == 0) {
                if (stopped || !loaded() || access(binary, X_OK)) kill(child, SIGTERM);
                usleep(200000);
            }
        }
        usleep(250000);
    }
    return 0;
}

int main(int argc, char** argv) try {
    const char* tty = UART;
    int flag;
    while ((flag = getopt(argc, argv, "t:vh")) != -1) {
        if (flag == 't')
            tty = optarg;
        else if (flag == 'v')
            verbose = true;
        else {
            fprintf(stderr, "Usage: ngage-bt [-v] [-t /dev/ttyS1] install | start | auto [PORT] | host [IP [PORT]] | join ADDRESS [PORT]\n"
                            "Default 127.0.0.1:6405. Trusted network or private tunnel only.\n");
            return flag == 'h' ? 0 : 2;
        }
    }
    int n = argc - optind;
    auto args = argv + optind;
    signal(SIGPIPE, SIG_IGN);
    for (int sig : {SIGINT, SIGTERM, SIGHUP})
        signal(sig, [](int) { stopped = 1; });
    ffi_set_log_callback([](int level, const char* file, int line, const char* message) {
        if (level >= 2)
            fprintf(stderr, "%s:%d %s\n", file, line, message);
    });
    if (n == 1 && !strcmp(args[0], "install")) {
        install();
        puts("NGage Bluetooth enabled. Load the core and open QD Bluetooth in the OSD.");
        fflush(stdout);
        return start();
    }
    if (n == 1 && !strcmp(args[0], "start")) return start();
    bool setup = n && !strcmp(args[0], "auto");
    bool host = n && !strcmp(args[0], "host");
    if (setup ? n > 2 : ((!host && (n < 2 || strcmp(args[0], "join"))) || n > 3))
        throw std::runtime_error("Expected host [IP [PORT]] or join ADDRESS [PORT]. Try -h");
    char* end = nullptr;
    long port = n == (setup ? 2 : 3) ? strtol(args[n - 1], &end, 10) : 6405;
    if ((end && *end) || port < 1 || port > 65535)
        throw std::runtime_error("Invalid TCP port");
    if (setup) return automatic(tty, port);
    const char* address = n >= 2 ? args[1] : "127.0.0.1";
    int net = network(host, address, port);
    Serial uart(tty);
    fprintf(stderr, "%s %s:%ld, UART %s. Select Serial bridge and reset the QD.\n",
            host ? "Hosting on" : "Joined", address, port, tty);
    return run(host, net, uart, false);
} catch (const std::exception& error) {
    fprintf(stderr, "ngage-bt: %s\n", error.what());
    return 1;
}
