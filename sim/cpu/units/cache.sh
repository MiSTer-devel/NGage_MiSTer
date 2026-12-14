#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
build=$root/sim/cpu/build/units-cache
mkdir -p "$build"
# Hold a translation through all generation values and check a bitmap
# on every read, including simultaneous fills and invalidations.
dir=$build/tlb
verilator --binary --timing --assert -j 8 --top-module tlb_buffer_tb --Mdir "$dir" \
    "$root/rtl/cpu/arm925t_ram.sv" "$root/rtl/cpu/arm925t_tlb_buffer.sv" \
    "$root/sim/cpu/units/tlb_buffer_tb.sv" > "$dir.log" 2>&1 || {
    cat "$dir.log"; exit 1;
}
"$dir/Vtlb_buffer_tb"

dir=$build/register_file
verilator --binary --timing --assert -j 4 --top-module register_file_tb --Mdir "$dir" \
    "$root/sim/stubs/altsyncram.sv" "$root/rtl/cpu/arm925t_ram.sv" \
    "$root/rtl/cpu/arm925t_register_file.sv" "$root/sim/cpu/units/register_file_tb.sv" > "$dir.log" 2>&1 || {
    cat "$dir.log"; exit 1;
}
"$dir/Vregister_file_tb"

dir=$build/store_queue
verilator --binary --timing --assert -j 4 --top-module store_queue_tb --Mdir "$dir" \
    "$root/sim/stubs/altdpram.sv" "$root/rtl/cpu/arm925t_store_queue.sv" \
    "$root/sim/cpu/units/store_queue_tb.sv" > "$dir.log" 2>&1 || {
    cat "$dir.log"; exit 1;
}
"$dir/Vstore_queue_tb"

for rtl in arm925t_wb_merger.sv arm925t_gen.v; do
    dir=$build/merger-$rtl
    verilator --binary --timing --assert -j 4 --top-module wb_merger_tb --Mdir "$dir" \
        -I"$root/rtl/cpu" "$root/rtl/cpu/$rtl" "$root/sim/cpu/units/wb_merger_tb.sv" > "$dir.log" 2>&1 || {
        cat "$dir.log"; exit 1;
    }
    "$dir/Vwb_merger_tb"
done

for latency in 0 3 9; do
    dir=$build/lat-$latency
    # Cache is the actual committed sv2v netlist. Unused debug outputs are
    # intentionally unconnected, like the CPU suite's device-only benches.
    verilator --binary --timing --assert -j 8 -Wno-fatal -Wno-lint -Wno-style \
        --top-module fetch_cache_tb -GLATENCY=$latency --Mdir "$dir" \
        "$root/rtl/cpu/arm925t_gen.v" "$root/sim/stubs/altsyncram.sv" "$root/sim/stubs/altdpram.sv" "$root"/rtl/cpu/arm925t_{core,decode,execute,fetch,forward,front_decode,predict,rotate}.sv \
        "$root/sim/cpu/units/fetch_cache_tb.sv" > "$dir.log" 2>&1 || {
        cat "$dir.log"; exit 1;
    }
    "$dir/Vfetch_cache_tb"
done
