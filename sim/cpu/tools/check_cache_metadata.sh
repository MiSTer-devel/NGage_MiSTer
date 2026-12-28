#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "$(dirname "$0")/../../.."
obj="$PWD/sim/cpu/build/obj-meta-docker"
mkdir -p "$obj"
sim/verilator.sh verilator --binary --timing --assert -j 8 -Wno-fatal -Wno-lint -Wno-style \
    -Wno-PINMISSING --top-module tb_cache_metadata -Irtl/cpu \
    --Mdir "$obj" \
    sim/cpu/tb/tb_cache_metadata.sv rtl/cpu/arm925t_cache_tag_ram.sv \
    rtl/cpu/arm925t_ram.sv sim/stubs/altsyncram.sv > "$obj/build.log" 2>&1 \
    || { tail -20 "$obj/build.log"; exit 1; }
sim/verilator.sh "$obj/Vtb_cache_metadata"
