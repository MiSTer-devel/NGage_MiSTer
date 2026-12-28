#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Build and run Linux models in the same toolchain. Keep absolute paths valid
# for Make dependencies, include directories and the bench input files.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
image=$(<"$root/sim/verilator.image")
exec docker run --rm --network none --user "$(id -u):$(id -g)" -e HOME=/tmp \
    -v "$root:$root" -w "$PWD" --entrypoint "$1" "$image" "${@:2}"
