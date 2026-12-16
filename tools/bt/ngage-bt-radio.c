// SPDX-License-Identifier: GPL-2.0-or-later
// One N-Gage QD on the MiSTer UART (or QEMU on loopback) owns one
// Bluetooth Classic controller. Independent of the virtual radio bridge.
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <err.h>
#include <errno.h>
#include <fcntl.h>
#include <getopt.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include <bluetooth/bluetooth.h>
#include <bluetooth/hci.h>

enum { QD_MAX = 520, QD_ACL = 339 };
static const char *uart = "/dev/ttyS1";
static int phone = -1, radio = -1, control = -1;
static unsigned index_id;
static bool serial, restore_power, verbose, ready;
static struct termios saved;
static volatile sig_atomic_t stopping;

static void stop(int sig) {
    (void)sig;
    stopping = 1;
}

static int check(int rc, const char *what) {
    if (rc < 0) {
        if (stopping && errno == EINTR) exit(0);
        err(1, "%s", what);
    }
    return rc;
}

static void cleanup(void) {
    if (radio >= 0) close(radio); // release HCI_CHANNEL_USER before returning to BlueZ
    if (serial) {
        if (tcsetattr(phone, TCSANOW, &saved)) warn("restore UART");
        close(phone);
    }
    if (restore_power) {
        if (ioctl(control, HCIDEVUP, index_id) && errno != EALREADY)
            warn("restore hci%u power", index_id);
    }
}

static bool loaded(void) {
    char name[32];
    FILE *f = fopen("/tmp/RBFNAME", "r");
    if (!f) return false;
    bool ok = fscanf(f, "%31s", name) == 1 && !strcmp(name, "NGage");
    fclose(f);
    return ok;
}

static void open_uart(void) {
    if (!loaded()) errx(1, "Load the NGage core and let the phone boot first");
    for (int i = 1; i <= 6; ++i) {
        char path[32];
        snprintf(path, sizeof path, "/tmp/uartmode%d", i);
        if (!access(path, F_OK)) errx(1, "Turn off the MiSTer UART service first");
    }
    phone = check(open(uart, O_RDWR | O_NONBLOCK | O_NOCTTY), uart);
    check(flock(phone, LOCK_EX | LOCK_NB), "UART in use");
    check(tcgetattr(phone, &saved), "read UART settings");
    struct termios raw = saved;
    cfmakeraw(&raw);
    raw.c_cflag &= ~CSTOPB;
    raw.c_cflag |= CLOCAL | CREAD | CRTSCTS;
    check(cfsetspeed(&raw, B230400), "UART speed");
    check(tcsetattr(phone, TCSAFLUSH, &raw), "configure UART");
    serial = true;
}

static void accept_qemu(unsigned port) {
    int listener = check(socket(AF_INET, SOCK_STREAM, 0), "QEMU socket");
    struct sockaddr_in addr = {
        .sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)
    };
    int yes = 1;
    check(setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof yes), "reuse port");
    check(bind(listener, (struct sockaddr *)&addr, sizeof addr), "bind loopback");
    check(listen(listener, 1), "listen");
    fprintf(stderr, "Waiting for one QEMU connection on 127.0.0.1:%u\n", port);
    phone = check(accept4(listener, NULL, NULL, SOCK_NONBLOCK), "QEMU connection");
    close(listener);
    check(setsockopt(phone, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof yes), "TCP_NODELAY");
}

static int hci_socket(void) {
    return check(socket(AF_BLUETOOTH, SOCK_RAW | SOCK_CLOEXEC, BTPROTO_HCI), "HCI socket");
}

static void adapter(bool probe) {
    control = hci_socket();
    struct hci_dev_info info = {.dev_id = index_id};
    check(ioctl(control, HCIGETDEVINFO, &info), "read adapter");
    if ((info.type >> 4) != HCI_PRIMARY || (info.features[4] & LMP_NO_BREDR))
        errx(1, "hci%u does not support Bluetooth Classic", index_id);
    bool up = info.flags & (1u << HCI_UP);
    if (info.flags & ((1u << HCI_RAW) | (1u << HCI_INIT) | (1u << HCI_INQUIRY)))
        errx(1, "hci%u is busy", index_id);
    // Ask for just one link. Never disconnect a controller to claim the adapter.
    struct hci_conn_list_req *links = calloc(1, sizeof *links + sizeof(struct hci_conn_info));
    if (!links) err(1, "connection list");
    links->dev_id = index_id;
    links->conn_num = 1;
    check(ioctl(control, HCIGETCONNLIST, links), "read Bluetooth connections");
    bool busy = links->conn_num != 0;
    free(links);
    if (busy) errx(1, "hci%u has a connected device. Disconnect it or choose another adapter", index_id);
    fprintf(stderr, "hci%u: %s, no active links, ACL %u x %u\n",
            index_id, up ? "powered" : "off", info.acl_mtu, info.acl_pkts);
    if (probe) return;

    // Take only this HCI interface. A USB reset could also drop MiSTer's Wi-Fi.
    radio = hci_socket();
    if (up) {
        check(ioctl(control, HCIDEVDOWN, index_id), "power down Bluetooth");
        restore_power = true;
    }
    struct sockaddr_hci addr = {
        .hci_family = AF_BLUETOOTH, .hci_dev = index_id, .hci_channel = HCI_CHANNEL_USER
    };
    check(bind(radio, (struct sockaddr *)&addr, sizeof addr), "claim HCI user channel");
}

static unsigned le16(const uint8_t *p) {
    return p[0] | (unsigned)p[1] << 8;
}

static int64_t now_ms(void) {
    struct timespec t;
    check(clock_gettime(CLOCK_MONOTONIC, &t), "clock");
    return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

static void wait_for(int fd, short events, int64_t deadline) {
    if (stopping) exit(0);
    int left = (int)(deadline - now_ms());
    struct pollfd p = {fd, events, 0};
    if (left <= 0 || !check(poll(&p, 1, left), "poll"))
        errx(1, "%s timed out", fd == radio ? "Bluetooth controller" : "QD link");
    if (!(p.revents & events)) errx(1, "Link closed during transfer");
}

// HCI user sockets preserve packet boundaries. The UART/TCP side is a
// stream with a two-byte big-endian length and a pad after the H4 type.
static void send_hci(const uint8_t *p, size_t n) {
    wait_for(radio, POLLOUT, now_ms() + 1000);
    if ((size_t)check(send(radio, p, n, MSG_DONTWAIT), "send HCI") != n)
        errx(1, "Short HCI write");
}

static size_t read_hci(uint8_t *p) {
    int n = check(recv(radio, p, HCI_MAX_FRAME_SIZE, MSG_TRUNC), "receive HCI");
    if (n == 0 || n > HCI_MAX_FRAME_SIZE) errx(1, "Invalid HCI datagram");
    if (p[0] == HCI_EVENT_PKT && (n < 3 || n != p[2] + 3))
        errx(1, "Invalid HCI event");
    if (p[0] == HCI_ACLDATA_PKT && (n < 5 || (unsigned)n != le16(p + 3) + 5))
        errx(1, "Invalid HCI data");
    return n;
}

static void reply(const uint8_t *p, size_t n) {
    uint8_t frame[QD_MAX + 2] = {0};
    if (n) {
        if (n + 1 > QD_MAX) errx(1, "Oversized QD reply");
        frame[0] = (n + 1) >> 8;
        frame[1] = (uint8_t)(n + 1);
        frame[2] = p[0];
        memcpy(frame + 4, p + 1, n - 1);
    }
    size_t size = n ? n + 3 : 2;
    int64_t deadline = now_ms() + 1000;
    for (size_t off = 0; off < size;) {
        wait_for(phone, POLLOUT, deadline);
        int sent = check(write(phone, frame + off, size - off), "write QD");
        if (!sent) errx(1, "QD link closed");
        off += sent;
    }
}

// Wait for the controller's own completion before acknowledging a CBUS
// reset. Old data and asynchronous events cannot cross this boundary.
static void initialize(const uint8_t *cmd) {
    send_hci(cmd, cmd[3] + 4);
    int64_t deadline = now_ms() + 2000;
    for (;;) {
        uint8_t p[HCI_MAX_FRAME_SIZE];
        wait_for(radio, POLLIN, deadline);
        size_t n = read_hci(p);
        if (n < 7 || p[0] != HCI_EVENT_PKT || p[1] != EVT_CMD_COMPLETE ||
            le16(p + 4) != le16(cmd + 1)) continue;
        if (p[6]) errx(1, "HCI %04x failed with status %02x", le16(cmd + 1), p[6]);
        return;
    }
}

static void from_phone(void) {
    static uint8_t frame[QD_MAX + 2];
    static size_t have;
    size_t length = have < 2 ? 0 : (frame[0] << 8) | frame[1];
    int n = check(read(phone, frame + have, length + 2 - have), "read QD");
    if (!n) exit(0);
    have += n;
    if (have < 2) return;
    length = (frame[0] << 8) | frame[1];
    if (length > QD_MAX || (length && length < 5)) errx(1, "Invalid CBUS length");
    if (have < length + 2) return;
    have = 0;
    if (!length) {
        static const uint8_t reset[] = {HCI_COMMAND_PKT, 3, 12, 0};
        // QD 4.10 never sets its phone class. Asphalt filters on it.
        static const uint8_t phone_class[] = {HCI_COMMAND_PKT, 0x24, 12, 3, 4, 2, 0x40};
        initialize(reset);
        initialize(phone_class);
        reply(NULL, 0);
        ready = true;
        fprintf(stderr, "QD controller ready\n");
        return;
    }
    if (!ready) return; // attached in the middle of a previous boot
    if (frame[3]) errx(1, "Invalid CBUS prefix");
    frame[3] = frame[2]; // remove padding without moving the payload
    uint8_t *p = frame + 3;
    if (p[0] == HCI_COMMAND_PKT) {
        if (length != 5u + p[3]) errx(1, "Invalid HCI command length");
        unsigned op = le16(p + 1);
        if (verbose) fprintf(stderr, "Command %04x\n", op);
        // Nokia's vendor command FC03 has no portable meaning on a USB
        // adapter. Keep vendor commands and stored key changes off the radio.
        if (op >= 0xfc00 || op == 0x0c0d || op == 0x0c11 || op == 0x0c12) {
            uint8_t unknown[] = {HCI_EVENT_PKT, EVT_CMD_COMPLETE, 4, 1, p[1], p[2], HCI_UNKNOWN_COMMAND};
            reply(unknown, sizeof unknown);
            return;
        }
    } else if (p[0] != HCI_ACLDATA_PKT || length < 6 || length != 6 + le16(p + 3)) {
        errx(1, "Invalid QD data");
    }
    send_hci(p, length - 1);
}

static void from_radio(void) {
    uint8_t p[HCI_MAX_FRAME_SIZE];
    size_t n = read_hci(p);
    if (!ready) return;
    if (p[0] == HCI_EVENT_PKT) {
        if (p[1] == EVT_VENDOR) return;
        if (verbose) fprintf(stderr, "Event %02x\n", p[1]);
        // Match the QD 1.1 profile without inventing an address, connection
        // handle or extra ACL credits. The host connects back to the real
        // address that the guest sends it over RFCOMM.
        if (n >= 7 && p[1] == EVT_CMD_COMPLETE && !p[6]) {
            unsigned op = le16(p + 4);
            if (op == 0x1001 && n == 15) {
                static const uint8_t version[] = {1, 0, 0, 1, 1, 0, 0, 0};
                memcpy(p + 7, version, sizeof version);
            } else if (op == 0x1003 && n == 15) {
                p[9] &= 0x0f;
                memset(p + 10, 0, 5);
            } else if (op == 0x1005 && n == 14) {
                if (!le16(p + 7) || !le16(p + 10)) errx(1, "No Classic ACL buffers");
                if (le16(p + 7) > QD_ACL) {
                    p[7] = QD_ACL & 255;
                    p[8] = QD_ACL >> 8;
                }
                if (le16(p + 10) > 8) {
                    p[10] = 8;
                    p[11] = 0;
                }
            }
        }
        reply(p, n);
    } else if (p[0] == HCI_ACLDATA_PKT) {
        // Modern controllers can return 1021-byte data. Split at the QD's
        // ACL limit, preserving the handle, broadcast flags and first PB.
        size_t left = n - 5;
        uint8_t *part = p;
        while (left > QD_ACL) {
            part[3] = QD_ACL & 255;
            part[4] = QD_ACL >> 8;
            reply(part, 5 + QD_ACL);
            part += QD_ACL;
            memcpy(part, p, 3);
            part[2] = (part[2] & 0xcf) | (ACL_CONT << 4);
            left -= QD_ACL;
        }
        part[3] = left & 255;
        part[4] = left >> 8;
        reply(part, 5 + left);
    }
}

static unsigned number(const char *s, unsigned lo, unsigned hi) {
    if (!*s || s[strspn(s, "0123456789")]) errx(2, "Expected a number, got '%s'", s);
    unsigned long n = strtoul(s, NULL, 10);
    if (n < lo || n > hi) errx(2, "Number out of range: %s", s);
    return n;
}

static int usage(int status) {
    fprintf(stderr, "Usage: ngage-bt-radio [--probe | --qemu PORT | -d] [-v] hciN\n"
                    "  --probe      Check adapter and links without changing anything\n"
                    "  --qemu PORT  One QEMU phone on 127.0.0.1 instead of the MiSTer UART\n"
                    "  -d           Run in background, log to /tmp/ngage-bt-radio.log\n"
                    "  -v           Log HCI command/event codes\n"
                    "Requires exclusive Bluetooth access. Use wired controls.\n");
    return status;
}

int main(int argc, char **argv) {
    static const struct option opts[] = {
        {"probe", no_argument, NULL, 'p'}, {"qemu", required_argument, NULL, 'q'},
        {"daemon", no_argument, NULL, 'd'}, {"help", no_argument, NULL, 'h'}, {0}
    };
    bool probe = false, background = false;
    unsigned port = 0;
    int opt;
    while ((opt = getopt_long(argc, argv, "dpq:vh", opts, NULL)) != -1) {
        switch (opt) {
        case 'd': background = true; break;
        case 'p': probe = true; break;
        case 'q': port = number(optarg, 1, 65535); break;
        case 'v': verbose = true; break;
        case 'h': return usage(0);
        default: return usage(2);
        }
    }
    if (optind + 1 != argc || strncmp(argv[optind], "hci", 3) ||
        probe + background + (port != 0) > 1) return usage(2);
    index_id = number(argv[optind] + 3, 0, HCI_DEV_NONE - 1);
    if (atexit(cleanup)) errx(1, "Cannot register cleanup");
    struct sigaction action = {.sa_handler = stop};
    sigemptyset(&action.sa_mask);
    check(sigaction(SIGTERM, &action, NULL), "SIGTERM");
    check(sigaction(SIGHUP, &action, NULL), "SIGHUP");
    check(sigaction(SIGINT, &action, NULL), "SIGINT");
    signal(SIGPIPE, SIG_IGN);

    if (probe) {
        adapter(true);
        return 0;
    }
    if (port) accept_qemu(port);
    else open_uart();
    adapter(false);
    if (background) {
        int log = check(open("/tmp/ngage-bt-radio.log", O_CREAT | O_TRUNC | O_WRONLY | O_NOFOLLOW, 0600), "log");
        check(daemon(0, 0), "daemon");
        check(dup2(log, STDERR_FILENO), "redirect log");
        close(log);
    }
    fprintf(stderr, "Using hci%u (PID %ld). %s\n", index_id, (long)getpid(),
            port ? "QEMU connected." : "Choose QD Bluetooth > Manual on reset > Serial bridge, then reset.");
    int64_t next_check = 0;
    while (!stopping) {
        if (serial && now_ms() >= next_check) {
            if (!loaded()) break;
            next_check = now_ms() + 250;
        }
        struct pollfd fds[] = {{phone, POLLIN, 0}, {radio, POLLIN, 0}};
        if (!check(poll(fds, 2, 250), "poll")) continue;
        if (fds[0].revents & (POLLHUP | POLLERR | POLLNVAL)) break;
        if (fds[1].revents & (POLLHUP | POLLERR | POLLNVAL)) errx(1, "Adapter disconnected");
        if (fds[1].revents & POLLIN) from_radio();
        if (fds[0].revents & POLLIN) from_phone();
    }
    return 0;
}
