#!/bin/zsh
# Build QDProbe.app, a measuring program for a real N-Gage QD and for the core.
# Needs arm-none-eabi-gcc. Output: build/phoneprobe/QDProbe.app and QDQuick.app
# (QDQuick runs only the questions the phone's first run left open: two minutes).
#
# Use: copy the file to System/Apps/QDProbe/QDProbe.app on a game card, start
# "QDProbe" from the phone's menu and leave it alone for about seven minutes
# (it prints its progress in a corner and ends by itself). The figures are in
# System/Apps/QDProbe/result.txt on the card; tools/phoneprobe/report.py
# turns one or two such files into clock counts.
set -euo pipefail
cd "$(dirname "$0")"
out=../../build/phoneprobe
mkdir -p $out
flags=(-mcpu=arm9tdmi -marm -mthumb-interwork -mfloat-abi=soft -O2 -ffreestanding -fno-builtin
       -fno-tree-loop-distribute-patterns -fno-common -fno-pic -Wall -Wextra)
arm-none-eabi-gcc $flags -c kernels.S -o $out/kernels.o
arm-none-eabi-gcc $flags -c entry.S -o $out/entry.o
# QDProbe: the whole set. QDQuick: the questions still open after the phone's first run, two minutes.
for app uid def in QDProbe 0x0A51D0BE "" QDQuick 0x0A51D0BF "-DQUICK -Wno-unused-function"; do
    arm-none-eabi-gcc $flags -DAPPNAME=\"$app\" ${=def} -c probe.c -o $out/$app.o
    arm-none-eabi-gcc $flags -nostdlib -Wl,-T,link.ld -Wl,--emit-relocs -Wl,--no-warn-rwx-segments \
        -Wl,-Map,$out/$app.map -o $out/$app.elf $out/entry.o $out/$app.o $out/kernels.o -lgcc
    python3 -I mke32.py $out/$app.elf $out/$app.app $uid
done
