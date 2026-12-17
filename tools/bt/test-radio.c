// SPDX-License-Identifier: GPL-2.0-or-later
// Linked only into ngage-bt-radio-test. Substitute the Linux Bluetooth
// interface with a packet socket owned by test_bt_radio.py.
#define _GNU_SOURCE
#undef NDEBUG
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>
#include <bluetooth/bluetooth.h>
#include <bluetooth/hci.h>

int __real_socket(int, int, int);
int __real_bind(int, const struct sockaddr *, socklen_t);
int __real_open(const char *, int, ...);
int __real_ioctl(int, unsigned long, ...);
FILE *__real_fopen(const char *, const char *);

int __wrap_socket(int domain, int type, int protocol) {
    if (domain != AF_BLUETOOTH) return __real_socket(domain, type, protocol);
    assert(protocol == BTPROTO_HCI && getenv("RADIO_FD"));
    return dup(atoi(getenv("RADIO_FD")));
}

int __wrap_bind(int fd, const struct sockaddr *addr, socklen_t len) {
    if (addr->sa_family != AF_BLUETOOTH) return __real_bind(fd, addr, len);
    const struct sockaddr_hci *h = (const struct sockaddr_hci *)addr;
    assert(h->hci_dev == 9 && h->hci_channel == HCI_CHANNEL_USER);
    if (!getenv("BUSY_BIND")) return 0;
    errno = EBUSY;
    return -1;
}

int __wrap_ioctl(int fd, unsigned long cmd, void *arg) {
    if (cmd == HCIGETDEVINFO) {
        struct hci_dev_info *info = arg;
        assert(info->dev_id == 9);
        info->flags = 1u << HCI_UP;
    } else if (cmd == HCIGETCONNLIST) {
        struct hci_conn_list_req *req = arg;
        req->conn_num = getenv("ACTIVE_LINK") != NULL;
    } else if (cmd == HCIDEVDOWN || cmd == HCIDEVUP) {
        fprintf(stderr, "Mock power %s\n", cmd == HCIDEVDOWN ? "off" : "on");
    } else return __real_ioctl(fd, cmd, arg); // musl termios also uses ioctl
    return 0;
}

int __wrap_open(const char *path, int flags, ...) {
    if (!strcmp(path, "/dev/null")) return __real_open(path, flags); // daemon(3)
    if (!strcmp(path, "/tmp/ngage-bt-radio.log")) {
        assert(getenv("RADIO_LOG"));
        return __real_open(getenv("RADIO_LOG"), flags, 0600);
    }
    assert(!strcmp(path, "/dev/ttyS1") && getenv("RADIO_UART"));
    return __real_open(getenv("RADIO_UART"), flags);
}

FILE *__wrap_fopen(const char *path, const char *mode) {
    assert(!strcmp(path, "/tmp/RBFNAME") && getenv("RADIO_CORE"));
    return __real_fopen(getenv("RADIO_CORE"), mode);
}
