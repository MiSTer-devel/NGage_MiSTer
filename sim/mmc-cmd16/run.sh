#!/bin/sh
# Focused native-MMC host cache test; run from donor repository root.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
rtl=${MMC_CMD16_RTL:-rtl/upp/upp_mmc.sv}
out=${MMC_CMD16_OUT:-build/sim/mmc-cmd16}
mkdir -p "$out"
iverilog -g2012 -s tb -o "$out/test" "$rtl" "$here/tb.v" > "$out/build.log" 2>&1
vvp "$out/test" > "$out/run.log" 2>&1
cat "$out/run.log"
grep -q '^PASS CMD16 ' "$out/run.log"
