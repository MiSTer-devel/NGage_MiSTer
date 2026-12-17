#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Standalone physical controller bridge. Only the BlueZ headers are needed.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
out=${OUT:-$root/build/bt/radio}
mkdir -p "$out"
inc=${BLUEZ_INCLUDE:-/usr/include}
if [[ ! -f "$inc/bluetooth/hci.h" ]]; then
    echo "Install libbluetooth-dev or set BLUEZ_INCLUDE to the directory containing bluetooth/hci.h" >&2
    exit 1
fi
if [[ -n ${CC:-} ]]; then
    compiler=("$CC")
else
    compiler=(zig cc -target arm-linux-musleabihf -mcpu=cortex_a9)
fi
flags=()
if [[ "$inc" != /usr/include ]]; then
    flags+=(-isystem "$inc")
elif [[ -z ${CC:-} ]]; then
    # Avoid mixing host libc headers with Zig's target libc.
    mkdir -p "$out/include"
    ln -sfn "$inc/bluetooth" "$out/include/bluetooth"
    flags+=(-isystem "$out/include")
fi
bin="$out/ngage-bt-radio"
if [[ ${1:-} == --test ]]; then
    bin+=-test
    flags+=("$root/tools/bt/test-radio.c" "-Wl,--wrap=socket,--wrap=bind,--wrap=ioctl,--wrap=open,--wrap=fopen")
elif (( $# )); then
    echo "Usage: $0 [--test]" >&2
    exit 2
fi
"${compiler[@]}" -std=c11 -Wall -Wextra -Os -static -s "${flags[@]}" \
    "$root/tools/bt/ngage-bt-radio.c" -o "$bin"
file "$bin"
