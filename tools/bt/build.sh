#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Cross-build a single static Linux/armhf executable. See docs/BLUETOOTH.md.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
out=${OUT:-$root/build/bt/native}
mkdir -p "$out"
cd "$out"

# RootCanal 1.13.0, including the corresponding fmt and PDL C++ backend.
revision=574dc62546e0adcfacb6d6df4776f9d4f24d32d8
if [[ ! -d src/.git ]]; then
    git clone --depth 1 -b v1.13.0 https://github.com/google/rootcanal.git src
fi
[[ $(git -C src rev-parse HEAD) == "$revision" ]] || { echo "Wrong RootCanal revision in $PWD/src" >&2; exit 1; }
git -C src submodule update --init --depth 1

# Google's Bazel build pins newer PDL and rand versions than rust/Cargo.toml.
# Keep the fetched sources intact and build a separate Cargo package.
target=armv7-unknown-linux-gnueabihf
mkdir -p rust gen/packets obj
cp -R src/rust/{src,build.rs,*.pdl} rust/
ln -sfn src/packets packets
sed -e 's/0\.4\.2/0.5.0/' -e 's/rand = "0.8.3"/rand = "0.10.2"/' \
    src/rust/Cargo.toml >rust/Cargo.toml
cargo build --release --target "$target" --manifest-path rust/Cargo.toml
cargo install --root "$PWD/pdl" --locked --debug --version '=0.5.0' pdl-compiler

# Generate the same three C++ packet headers as RootCanal's packets/BUILD.
for pair in hci=bluetooth::hci bredr_bb=bredr_bb link_layer=model::packets; do
    file=${pair%=*}_packets
    extra=()
    if [[ $file != hci_packets ]]; then extra=(--using-namespace bluetooth::hci); fi
    pdl/bin/pdlc "src/packets/$file.pdl" >"gen/$file.json"
    python3 src/third_party/pdl/pdl-compiler/scripts/generate_cxx_backend.py \
        --input "gen/$file.json" --output "gen/packets/$file.h" \
        --namespace "${pair#*=}" --include-header hci/address.h "${extra[@]}"
done
protoc --cpp_out=gen -I src/proto src/proto/rootcanal/configuration.proto

# Only build the controller FFI sources. The standalone RootCanal server,
# test console, sniffers and HCI socket implementation are unnecessary.
sed -n '/name = "librootcanal_ffi.so"/,/copts = /s/ *"\(.*\.cc\)",/src\/\1/p' src/BUILD >sources
printf '%s\n' src/lib/log.cc src/third_party/fmtlib/src/format.cc gen/rootcanal/configuration.pb.cc >>sources
export CXX=${CXX:-arm-linux-gnueabihf-g++}
export DEPS=${DEPS:-/usr}
export PKG_CONFIG_LIBDIR="$DEPS/lib/arm-linux-gnueabihf/pkgconfig"
read -ra libs <<<"$(pkg-config --static --libs-only-l protobuf libcrypto)"
compile() {
    "$CXX" -std=c++20 -O2 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard \
        -ffunction-sections -fdata-sections -DNDEBUG -DFMT_USE_USER_DEFINED_LITERALS=0 \
        -Isrc -Isrc/include -Isrc/rust/include -Isrc/third_party/fmtlib/include \
        -Isrc/third_party/pdl/pdl-compiler/scripts -Igen \
        -idirafter "$DEPS/include/arm-linux-gnueabihf" -idirafter "$DEPS/include" \
        -Wno-psabi "$@"
}
export -f compile
xargs -a sources -P "${JOBS:-4}" -n1 bash -c \
    'compile -include string.h -Wno-deprecated-declarations -c "$0" -o "obj/${0##*/}.o"'
mapfile -t sources <sources
objects=("${sources[@]##*/}")
objects=("${objects[@]/#/obj/}")
compile -Wall -Wextra -static -pthread -Wl,--gc-sections -s "$root/tools/bt/ngage-bt.cpp" \
    "${objects[@]/%/.o}" "rust/target/$target/release/librootcanal_rs.a" \
    -L"$DEPS/lib/arm-linux-gnueabihf" "${libs[@]}" -latomic -ldl -o ngage-bt
file "$PWD/ngage-bt"
