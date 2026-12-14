#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Quartus 17.0.2 trial of the CPU alone (cpu_trial.v around arm925t_gen.v),
# in the Docker image on the build server.
#   sim/cpu/quartus/run.sh            full compile, summary and worst paths
#   TRIAL=arm925t_execute sim/cpu/quartus/run.sh   F1/F2/D1/D2/S/A with registered producers
#   TRIAL=arm925t_decode sim/cpu/quartus/run.sh   F1/F2/D1/D2 and register file
#   TRIAL=arm925t_frontend sim/cpu/quartus/run.sh   F1/F2 component only
#   SEED=3 MHZ=96 sim/cpu/quartus/run.sh   another fitter seed / clock
# Results land in sim/cpu/build/quartus[-SEED-MHZ]/. At most four Quartus
# builds may run globally, with at most two unit-trial builds.
# Check docker ps before launching.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
host=${BUILD_HOST:-ubuntu}
seed=${SEED:-1}
mhz=${MHZ:-104}
trial=${TRIAL:-cpu}
case "$trial" in
    cpu) trial_suffix="" ;;
    arm925t_frontend) trial_suffix="-unit-frontend" ;;
    arm925t_decode) trial_suffix="-unit-decode" ;;
    arm925t_execute) trial_suffix="-unit-execute" ;;
    *) echo "unknown TRIAL: $trial" >&2; exit 2 ;;
esac
sfx="$trial_suffix"
[[ $seed == 1 && $mhz == 104 ]] || sfx="$trial_suffix-$seed-$mhz"
dir=${BUILD_DIR:-dev/mister/ngage-cpu-quartus$sfx}
image=theypsilon/quartus-lite-c5:17.0.2.docker0
out=${TRIAL_OUT:-$root/sim/cpu/build/quartus$sfx}
mkdir -p "$out"

running=$(ssh "$host" "docker ps --format '{{.Image}}' | grep -c quartus || true")
if (( running >= 4 )); then
	echo "four Quartus builds are already running on $host; try later" >&2
	exit 1
fi
if [[ $trial == arm925t_* || $dir == *-unit-* ]]; then
    ours=$(ssh "$host" "docker ps -q --filter ancestor=$image | xargs -r docker inspect --format '{{range .Mounts}}{{.Source}} {{end}}' | grep -ic arm9v2 || true")
    if (( ours >= 2 )); then
        echo "two unit-trial Quartus containers already run on $host; try later" >&2
        exit 1
    fi
fi
ssh "$host" "mkdir -p \$HOME/$dir"
if [[ $trial == arm925t_execute ]]; then
    sv2v -I "$root/rtl/cpu" --top=cpu_trial "$root"/rtl/cpu/arm925t_{core,decode,execute,fetch,forward,front_decode,predict,rotate}.sv \
        "$root/rtl/cpu/arm925t_alu.sv" "$root/rtl/cpu/arm925t_ram_nopipe.sv" \
        "$root/rtl/cpu/arm925t_mode_decoder.sv" "$root/rtl/cpu/arm925t_register_file.sv" "$root/rtl/cpu/arm925t_ram.sv" \
        "$root/sim/cpu/units/front_execute.sv" \
        "$here/arm925t_execute_trial.sv" > "$out/arm925t_gen.v"
    printf '// Component top included in arm925t_gen.v\n' > "$out/cpu_trial.v"
    rsync -a "$out/arm925t_gen.v" "$out/cpu_trial.v" "$host:$dir/"
elif [[ $trial == arm925t_decode ]]; then
    sv2v -I "$root/rtl/cpu" --top=cpu_trial "$root"/rtl/cpu/arm925t_{core,decode,execute,fetch,forward,front_decode,predict,rotate}.sv \
        "$root/rtl/cpu/arm925t_ram_nopipe.sv" \
        "$root/rtl/cpu/arm925t_mode_decoder.sv" "$root/rtl/cpu/arm925t_register_file.sv" "$root/rtl/cpu/arm925t_ram.sv" \
        "$here/arm925t_decode_trial.sv" > "$out/arm925t_gen.v"
    printf '// Component top included in arm925t_gen.v\n' > "$out/cpu_trial.v"
    rsync -a "$out/arm925t_gen.v" "$out/cpu_trial.v" "$host:$dir/"
elif [[ $trial == arm925t_frontend ]]; then
    sv2v --top=cpu_trial "$root"/rtl/cpu/arm925t_{fetch,predict}.sv \
        "$root/rtl/cpu/arm925t_ram_nopipe.sv" "$here/arm925t_frontend_trial.sv" > "$out/arm925t_gen.v"
    printf '// Component top included in arm925t_gen.v\n' > "$out/cpu_trial.v"
    rsync -a "$out/arm925t_gen.v" "$out/cpu_trial.v" "$host:$dir/"
else
    cp "$here/cpu_trial.v" "$out/cpu_trial.v"
    rsync -a "$out/cpu_trial.v" "$root/rtl/cpu/arm925t_gen.v" "$host:$dir/"
fi
rsync -a "$here"/cpu_trial.{sdc,qpf,qsf} "$here/report.tcl" "$host:$dir/"
period=$(awk -v m="$mhz" 'BEGIN { printf "%.3f", 1000 / m }')
ssh "$host" "cd $dir && sed -i 's/^set_global_assignment -name SEED .*/set_global_assignment -name SEED $seed/' cpu_trial.qsf && sed -i 's/-period [0-9.]*/-period $period/' cpu_trial.sdc"
docker_run="docker run --rm --user \$(id -u):\$(id -g) -e HOME=/tmp -v \$HOME/$dir:/project -w /project $image"
ssh "$host" "$docker_run /opt/intelFPGA_lite/quartus/bin/quartus_sh --flow compile cpu_trial" > "$out/compile.log" 2>&1 || { tail -40 "$out/compile.log"; exit 1; }
ssh "$host" "$docker_run /opt/intelFPGA_lite/quartus/bin/quartus_sta -t report.tcl" > "$out/sta.log" 2>&1 || { tail -40 "$out/sta.log"; exit 1; }
rsync -a "$host:$dir/output_files/cpu_trial.fit.summary" "$host:$dir/output_files/cpu_trial.sta.summary" \
	"$host:$dir/output_files/paths_*.txt" "$host:$dir/output_files/detail_*.txt" "$out/"
grep -h "Logic utilization\|Total registers\|Total RAM Blocks\|Total block memory\|Total DSP" "$out/cpu_trial.fit.summary" || true
grep -h "^CORNER\|^HOLD" "$out/sta.log" || tail -20 "$out/compile.log"
