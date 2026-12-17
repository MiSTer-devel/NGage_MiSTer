#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Build the optional MiSTer UART service with the BlueZ Classic controller.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
out=${OUT:-$root/build/bt/native}
mkdir -p "$out"
cd "$out"
rev=7ee714ce58a25b5c350294d80d34b7428ac50706
if [[ ! -f $rev.tar.gz ]]; then
    curl --fail --location --retry 2 "https://codeload.github.com/bluez/bluez/tar.gz/$rev" -o "$rev.tar.gz"
fi
echo "7c01f3638b18748e69608969fa60ca811a376a0302455ffce1a34df24ec904a1  $rev.tar.gz" | sha256sum -c -
tar -xzf "$rev.tar.gz"
src="$PWD/bluez-$rev"
cross=${CROSS_COMPILE-arm-none-linux-gnueabihf-}
flags=(-ffunction-sections -fdata-sections -I"$src" -I"$src/lib")
link=(-pthread "-Wl,--gc-sections")
if [[ -n $cross ]]; then
    flags+=(-mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard)
fi
if [[ -n ${SYSROOT:-} ]]; then flags+=("--sysroot=$SYSROOT"); fi
if [[ -n ${SANITIZE:-} ]]; then
    flags+=(-O2 -g "-fsanitize=address,undefined" -fno-omit-frame-pointer)
else
    # Let the compiler specialize btdev_create for a Classic-only controller.
    flags+=(-Os -flto)
    link+=(-s)
fi
objects=()
for source in emulator/btdev.c src/shared/{util,queue,crypto,ecc}.c lib/bluetooth/bluetooth.c; do
    object=${source##*/}.o
    "${cross}gcc" "${flags[@]}" -DHAVE_LINUX_IF_ALG_H -DHAVE_LINUX_TYPES_H \
        -DHAVE_GETRANDOM -DHAVE_SYS_RANDOM_H -c "$src/$source" -o "$object"
    objects+=("$object")
done
# C++ puts the opaque struct tag and the C pointer typedef in the same namespace.
sed 's/struct btdev_callback /struct btdev_callback_data /' "$src/emulator/btdev.h" >btdev-cxx.h
"${cross}g++" "${flags[@]}" -I. -std=c++20 -Wall -Wextra -Wno-psabi \
    -c "$root/tools/bt/ngage-bt.cpp" -o bridge.o
"${cross}g++" "${flags[@]}" "${link[@]}" bridge.o "${objects[@]}" -o ngage-bt
"${cross}size" ngage-bt
wc -c ngage-bt
