#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Independently written front-end checks against the CPU RTL.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
build=$root/sim/cpu/build/docker/units-frontend
mkdir -p "$build"
sources=("$root"/rtl/cpu/arm925t_{fetch,predict}.sv "$root/rtl/cpu/arm925t_ram_nopipe.sv")
for bench in predict fetch; do
    # One configuration, the core's: the modules' own defaults.
    dir=$build/$bench
    verilator --binary --timing --assert -j 8 -Wall -Wno-DECLFILENAME \
        --top-module "${bench}_tb" --Mdir "$dir" \
        "${sources[@]}" "$root/sim/cpu/units/${bench}_tb.sv" > "$dir.log" 2>&1 || {
        cat "$dir.log"; exit 1;
    }
    "$dir/V${bench}_tb"
done
