#!/bin/zsh
# Build QDProbe and QDQuick for the N-Gage QD and MiSTer.
# Requires arm-none-eabi-gcc. Both apps go in build/phoneprobe/.
# See docs/PROGRESS-LOG.md for card paths, runtime and result analysis.
set -euo pipefail
cd "$(dirname "$0")"
out=../../build/phoneprobe
mkdir -p $out
flags=(-mcpu=arm9tdmi -marm -mthumb-interwork -mfloat-abi=soft -O2 -ffreestanding -fno-builtin
       -fno-tree-loop-distribute-patterns -fno-common -fno-pic -Wall -Wextra)
arm-none-eabi-gcc $flags -c kernels.S -o $out/kernels.o
arm-none-eabi-gcc $flags -c entry.S -o $out/entry.o
# QDQuick runs a two-minute subset of QDProbe.
for app uid def in QDProbe 0x0A51D0BE "" QDQuick 0x0A51D0BF "-DQUICK -Wno-unused-function"; do
    arm-none-eabi-gcc $flags -DAPPNAME=\"$app\" ${=def} -c probe.c -o $out/$app.o
    arm-none-eabi-gcc $flags -nostdlib -Wl,-T,link.ld -Wl,--emit-relocs -Wl,--no-warn-rwx-segments \
        -Wl,-Map,$out/$app.map -o $out/$app.elf $out/entry.o $out/$app.o $out/kernels.o -lgcc
    python3 -I mke32.py $out/$app.elf $out/$app.app $uid
done
