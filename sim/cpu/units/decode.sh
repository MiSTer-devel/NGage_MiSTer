#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
build=$root/sim/cpu/build/docker/units-decode
mkdir -p "$build"
sources=("$root/rtl/cpu/arm925t_decode.sv" "$root/rtl/cpu/arm925t_mode_decoder.sv" "$root/rtl/cpu/arm925t_register_file.sv")
dir=$build/obj
verilator --binary --timing --assert -j 8 -Wall -Wno-DECLFILENAME \
    -Wno-UNUSEDPARAM -Wno-PINCONNECTEMPTY -I"$root/rtl/cpu" \
    --top-module decode_tb --Mdir "$dir" "${sources[@]}" \
    "$root/sim/cpu/units/decode_tb.sv" > "$dir.log" 2>&1 || { cat "$dir.log";exit 1; }
"$dir/Vdecode_tb"
