#!/bin/sh
# Portable donor test: copy beside tb.v, then run from donor repository root.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
rtl=${MMC_VERSION_RTL:-rtl/board}
out=${MMC_VERSION_OUT:-build/sim/mmc-footer-version}
mkdir -p "$out"
iverilog -g2012 -DNGAGE_DEBUG=1 -s tb -o "$out/test" "$rtl/sdp_ram.sv" "$rtl/tdp_ram.sv" "$rtl/mmc_card.sv" "$here/tb.v" > "$out/build.log" 2>&1
vvp "$out/test" > "$out/run.log"
cat "$out/run.log"
grep -q '^PASS MMC footer version' "$out/run.log"
