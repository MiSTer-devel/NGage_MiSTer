#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
bridge=/media/fat/games/NGage/ngage-bt
if [ ! -x "$bridge" ]; then
    echo "Missing executable on SD card"
    echo "games/NGage/ngage-bt"
    echo "Copy it there and try again."
    exit 1
fi

if result=$("$bridge" install 2>&1); then
    echo "N-Gage Bluetooth enabled."
    echo "Load NGage and open"
    echo "QD Bluetooth in the OSD."
    echo "No reboot needed."
else
    echo "Bluetooth install failed."
    printf '%s\n' "$result"
    exit 1
fi
