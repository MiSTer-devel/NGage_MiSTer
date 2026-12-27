#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Fitter-seed sweep of the CPU trial on the build server, one compile at a
# time and never more than two Quartus builds on the server in all.
#
#   sim/cpu/quartus/sweep.sh TAG "SEEDS" [QSF_EDIT]   start (returns at once)
#   sim/cpu/quartus/sweep.sh TAG                      print the results so far
#
# Set BUILD_HOST to the SSH host. Each TAG and seed gets its own directory
# under BUILD_DIR. The trial uses rtl/cpu directly. QSF_EDIT is a sed
# expression applied to cpu_trial.qsf (e.g. to switch register retiming off).
# MHZ (default 104) sets the clock.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
host=${BUILD_HOST:?Set BUILD_HOST to the SSH host}
tag=${1:?Supply a tag for this sweep}
[[ $tag =~ ^[[:alnum:]_.-]+$ ]] || { echo "Invalid tag: $tag" >&2; exit 2; }
prefix=${BUILD_DIR:-.cache/NGage_MiSTer}/cpu-trial-$tag
image=theypsilon/quartus-lite-c5:17.0.2.docker0

if [[ $# -lt 2 ]]; then
	ssh "$host" "sh -s -- '$prefix'" <<'EOF'
for d in "$HOME/$1"-[0-9]*; do
	[ -d "$d" ] || continue
	c=$(awk '/^CORNER/ {printf "%s ", $NF}' "$d/sta.log" 2>/dev/null)
	h=$(awk '/^HOLD/ {printf "%s ", $NF}' "$d/sta.log" 2>/dev/null)
	a=$(awk '/Logic utilization/ {print $6}' "$d/output_files/cpu_trial.fit.summary" 2>/dev/null)
	echo "seed ${d##*-}: ${c:-running} ${h:+hold $h}${a:+ALMs $a}"
done
EOF
	exit 0
fi
seeds=$2
[[ $seeds =~ ^[0-9]+(\ [0-9]+)*$ ]] || { echo 'Supply space-separated numeric seeds.' >&2; exit 2; }
edit=${3:-}
mhz=${MHZ:-104}
period=$(awk -v m="$mhz" 'BEGIN { printf "%.3f", 1000 / m }')
stage=$(mktemp -d "${TMPDIR:-/tmp}/sweep.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/rtl/cpu"
cp "$root"/rtl/cpu/arm925t*.{sv,svh,qip} "$stage/rtl/cpu/"
cp "$here"/cpu_trial.{sv,qpf} "$here/report.tcl" "$stage/"
sed "s/-period [0-9.]*/-period $period/" "$here/cpu_trial.sdc" > "$stage/cpu_trial.sdc"
sed -e "$edit" "$here/cpu_trial.qsf" > "$stage/cpu_trial.qsf"
cat > "$stage/loop.sh" <<'EOF'
#!/bin/sh
set -eu
prefix=$1
image=$2
shift 2
for s do
	d=$HOME/$prefix-$s
	mkdir "$d"
	cp -R "$HOME/$prefix-src/." "$d/"
	sed "s/^set_global_assignment -name SEED .*/set_global_assignment -name SEED $s/" \
		"$HOME/$prefix-src/cpu_trial.qsf" > "$d/cpu_trial.qsf"
	while [ "$(docker ps --format '{{.Image}}' | grep -c quartus)" -ge 2 ]; do sleep 30; done
	docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$d:/project" -w /project "$image" \
		/opt/intelFPGA_lite/quartus/bin/quartus_sh --flow compile cpu_trial > "$d/compile.log" 2>&1
	docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$d:/project" -w /project "$image" \
		/opt/intelFPGA_lite/quartus/bin/quartus_sta -t report.tcl > "$d/sta.log" 2>&1
done
EOF
ssh "$host" "mkdir -p $prefix-src"
rsync -a --delete "$stage/" "$host:$prefix-src/"
ssh "$host" "nohup sh $prefix-src/loop.sh '$prefix' '$image' $seeds > $prefix-src/loop.log 2>&1 < /dev/null &"
echo "sweep $tag started: seeds $seeds at $mhz MHz"
