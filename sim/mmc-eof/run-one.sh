#!/bin/sh
# Portable focused donor test: run from the donor repository root after copying
# tb.v and this script to sim/mmc-eof/ (or set MMC_EOF_RTL explicitly).
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
rtl=${MMC_EOF_RTL:-rtl/board}
out=${MMC_EOF_OUT:-build/sim/mmc-eof}
mkdir -p "$out"
iverilog -g2012 -DNGAGE_DEBUG=1 -s tb -o "$out/test" "$rtl/sdp_ram.sv" "$rtl/tdp_ram.sv" "$rtl/mmc_card.sv" "$here/tb.v" > "$out/build.log" 2>&1
vvp "$out/test" > "$out/run.log"
cat "$out/run.log"
grep -q '^PASS MMC payload EOF' "$out/run.log"
