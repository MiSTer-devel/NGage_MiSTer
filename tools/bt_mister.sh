#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Run on the computer with the bridge (or its local SSH forward).
# Start after loading the core, before resetting the QD in serial mode.
set -eu
exec ssh -T -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 \
    -R "127.0.0.1:16405:127.0.0.1:${NGAGE_BT_PORT:-6405}" "${1:-root@mister}" '
    set -eu
    if [ "$(cat /tmp/RBFNAME)" != NGage ]; then
        echo "Load the NGage core first." >&2
        exit 1
    fi
    if fuser /dev/ttyS1 >/dev/null 2>&1; then
        echo "MiSTer UART is already in use." >&2
        exit 1
    fi
    echo "Connecting QD Bluetooth. Choose Serial bridge and reset the phone." >&2
    exec socat /dev/ttyS1,rawer,b230400,crtscts,clocal,cread TCP4:127.0.0.1:16405,nodelay
'
