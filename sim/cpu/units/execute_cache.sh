#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
build=$root/sim/cpu/build/docker/units-execute-cache
mkdir -p "$build"
for latency in 0 3 9; do
    dir=$build/lat-$latency
    verilator --binary --timing --assert -j 8 -Wno-fatal -Wno-lint -Wno-style \
        --top-module execute_cache_tb -GLATENCY=$latency --Mdir "$dir" \
        -I"$root/rtl/cpu" "$root"/rtl/cpu/arm925t*.sv \
        "$root/sim/stubs/altsyncram.sv" "$root/sim/stubs/altdpram.sv" \
        "$root/sim/cpu/units/front_execute.sv" \
        "$root/sim/cpu/units/execute_cache_tb.sv" > "$dir.log" 2>&1 || { cat "$dir.log";exit 1; }
    "$dir/Vexecute_cache_tb"
done
