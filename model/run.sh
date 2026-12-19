#!/bin/zsh
# Run the N-Gage QD reference model. See docs/BUILDING.md for flash images.
#
#   model/run.sh [-g] [-w] [-t SECONDS] [-- extra QEMU arguments]
#   -g   Wait for GDB on port 1234.
#   -w   Open a Cocoa window for the LCD. The default is headless.
#   -t   Stop after SECONDS of wall time. Guest time can advance faster.
#
# Files
#   NGAGE_FLASH0    Raw CS0 with NOS still scrambled
#   NGAGE_FLASH1    Raw CS1
#   NGAGE_OUT       Logs and screenshots (default model/.out)
#   NGAGE_C         C: drive, 4 MiB (default $NGAGE_OUT/c.vhd)
#   NGAGE_PMM       Settings, 64 KiB (default $NGAGE_OUT/pmm.vhd)
#   NGAGE_MMC       Raw image with <image>.cid and <image>.csd
#   NGAGE_MMC_SAVE  Destination for a modified card on exit
#   NGAGE_BT_PORT   Join a MiSTer hosting QD Bluetooth on this port (6405)
#   NGAGE_BT_HOST   MiSTer address (default 127.0.0.1 for local tests)
#
# model/args.sh gives the default flash paths. The model creates C: and
# PMM together if both files are absent. It writes changes back on exit.
# Set either path to "none" to disable that overlay.
#
# Clock and audio
#   NGAGE_RTC       QEMU -rtc base value (default localtime)
#   NGAGE_ICOUNT    Default shift=4,sleep=off (16 ns per instruction,
#                   skips idle time). Bluetooth uses sleep=on,align=on.
#                   Use "none" for wall-clock time.
#   NGAGE_AUDIO     QEMU audio driver, e.g. coreaudio (default none).
#                   The model always writes audio.wav and audio.log.
#                   For playback use NGAGE_ICOUNT=shift=4,sleep=on,align=on.
#
# Diagnostics
#   NGAGE_TRACE     Physical ranges lo-hi[:lo-hi] to record in regs.log
#   NGAGE_SHOT      Guest seconds between screenshots (0 for exit only)
#   NGAGE_LOGTIME   Guest timestamps in kern.log and cbus.log (default on)
#   NGAGE_PCSAMPLE  Output file for PC and mode every guest millisecond
#   NGAGE_EXCLOG    Exception, interrupt and CP15 log for model/tools/excstat.py
#   NGAGE_DCSIM     FILE,t0=SEC,t1=SEC for model/tools/dcstat.py
#
# NGAGE_KEYS accepts a script with one "<guest seconds> down|up <key>"
# event per line. Keys are up, down, left, right, ok, lsk, rsk, menu, call,
# end, clear, edit, 0-9, star, hash and power.
#
# Window keys (-w) use arrows, Return for OK, F1/F2 for soft keys, F3 for
# Menu, F4 for Call, F5/Esc for End, F6 for Power, Backspace for Clear,
# Shift for Edit, digits and keypad * and / for * and #.
set -euo pipefail
cd "$(dirname "$0")/.."

gdb=()
display=(-display none)
timeout=0
while getopts "gwt:" opt; do
    case $opt in
        g) gdb=(-S -s) ;;
        w) display=(-display cocoa) ;;
        t) timeout=$OPTARG ;;
        *) exit 1 ;;
    esac
done
shift $((OPTIND - 1))
[[ "${1:-}" == "--" ]] && shift

source model/args.sh
cmd=("${qemu[@]}" "${display[@]}" -monitor none "${gdb[@]}" "$@")
if (( timeout > 0 )); then
    timeout -s INT "$timeout" "${cmd[@]}" || true
else
    "${cmd[@]}"
fi
