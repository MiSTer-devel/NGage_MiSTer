#!/bin/zsh
# Build QDBench.app: the payload bench's kernels (sim/cpu/payload-bench) as a
# program for a real N-Gage QD and for the core. Needs arm-none-eabi-gcc and a
# Python with Unicorn and Pillow (PYTHON=..., default python3).
#
#   tools/phonebench/build.sh --rom core.bin --spmark-dir DIR --fixtures DIR
#
# The three inputs are the bench's own (its README says what they are). The
# outputs, build/phonebench/QDBench.app and QDBenchQ.app (a short first try:
# about a minute and a half), hold the parts of those files that the
# kernels run: they are for the builder's own phone, not for passing on.
#
# Use: copy it to System/Apps/QDBench/QDBench.app on a game card, start
# "QDBench" from the phone's menu and leave the phone alone until the menu is
# back (about six minutes; the screen stays white). The figures are in
# System/Apps/QDBench/result.txt on the card; tools/phonebench/report.py
# prints one or more such files side by side.
set -euo pipefail
here=${0:A:h}
probe=$here/../phoneprobe
out=$here/../../build/phonebench
mkdir -p $out
${PYTHON:-python3} $here/mkcases.py "$@" -o $out/cases.c
flags=(-mcpu=arm9tdmi -marm -mthumb-interwork -mfloat-abi=soft -O2 -ffreestanding -fno-builtin
       -fno-tree-loop-distribute-patterns -fno-common -fno-pic -Wall -Wextra)
arm-none-eabi-gcc $flags -c $probe/kernels.S -o $out/kernels.o
arm-none-eabi-gcc $flags -c $probe/entry.S -o $out/entry.o
arm-none-eabi-gcc $flags -c $here/tramp.S -o $out/tramp.o
arm-none-eabi-gcc $flags -I$here -c $out/cases.c -o $out/cases.o
# QDBench: eight seconds a kernel, two passes. QDBenchQ: two seconds, one pass (a first try).
for app uid def in QDBench 0x0A51D0C0 "" QDBenchQ 0x0A51D0C1 "-DTARGET=128u -DPASSES=1u"; do
    arm-none-eabi-gcc $flags -DAPPNAME=\"$app\" ${=def} -c $here/bench.c -o $out/$app.o
    arm-none-eabi-gcc $flags -nostdlib -Wl,-T,$probe/link.ld -Wl,--emit-relocs -Wl,--no-warn-rwx-segments \
        -Wl,-Map,$out/$app.map -o $out/$app.elf \
        $out/entry.o $out/$app.o $out/tramp.o $out/cases.o $out/kernels.o -lgcc
    python3 -I $probe/mke32.py $out/$app.elf $out/$app.app $uid
done
