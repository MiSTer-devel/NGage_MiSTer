#!/bin/zsh
# Fits of a git revision on the build server, one Quartus build per fitter
# seed, for comparing trees (not for a release: ./build.sh builds the
# working tree, tools/seed_sweep.sh sweeps it).
#
#   tools/fit_remote.sh start NAME REF SEED...   start the builds, detached
#   tools/fit_remote.sh wait  NAME SEED...       wait for them, fetch results
#   tools/fit_remote.sh paths BUILD FROM TO [N]  worst paths of a kept build
#
# start: each build is `git archive REF` in ~/dev/mister/ngt/NAME-sSEED on
# the server ($BUILD_HOST, default ubuntu) with the seed put into NGage.qsf
# and tools/timing_detail.tcl of the working tree beside it; the folder,
# with its database, stays for later timing queries. Keep to four builds
# at a time there. The core's version date is rtl/version.vh, not the day
# of the build: fits of the same sources and seed are the same on any day.
# wait: results land in build/sweeps/t-NAME-sSEED/ (ignored by git): the
# corners, the 30 worst paths, the fit and timing summaries and
# timing-detail/. tools/fit_compare.py and tools/fit_endpoints.py read them.
# paths: the N worst paths (default 2) from pattern FROM to pattern TO
# (either may be '') of build NAME-sSEED, point by point.
set -u
root=${0:A:h:h}
host=${BUILD_HOST:-ubuntu}
image=theypsilon/quartus-lite-c5:17.0.2.docker0
q=/opt/intelFPGA_lite/quartus/bin
cmd=$1; shift
case $cmd in
start)
  name=$1; ref=$2; shift 2
  sha=$(git -C $root rev-parse $ref) || exit 1
  for seed in "$@"; do
    dir=dev/mister/ngt/$name-s$seed
    out=$root/build/sweeps/t-$name-s$seed
    rm -rf $out; mkdir -p $out
    print -r -- "$sha $ref seed $seed started $(date -u +%FT%TZ)" > $out/ref.txt
    ssh $host "rm -rf \$HOME/$dir && mkdir -p \$HOME/$dir/build \$HOME/$dir/output_files" || exit 1
    git -C $root archive $sha | ssh $host "tar -x -C \$HOME/$dir" || exit 1
    ssh $host "cat > \$HOME/$dir/tools/timing_detail.tcl" < $root/tools/timing_detail.tcl || exit 1
    ssh $host "cd \$HOME/$dir && sed -i 's/^set_global_assignment -name SEED .*/set_global_assignment -name SEED $seed/' NGage.qsf && cat > run.sh && chmod +x run.sh && (nohup setsid ./run.sh > /dev/null 2>&1 &)" <<RUN
#!/bin/bash
cd "\$(dirname "\$0")"
run() { docker run --rm --user \$(id -u):\$(id -g) -e HOME=/tmp -v "\$PWD":/project -w /project $image "\$@"; }
run $q/quartus_sh --flow compile NGage > build/compile.log 2>&1; echo "compile exit \$?" > build/exit.txt
run $q/quartus_sta -t tools/report_timing.tcl > build/sta.log 2>&1; echo "sta exit \$?" >> build/exit.txt
run $q/quartus_sta -t tools/timing_detail.tcl > build/detail.log 2>&1; echo "detail exit \$?" >> build/exit.txt
cat build_id.v >> build/exit.txt; echo >> build/exit.txt
date -u +%FT%TZ > build/done
RUN
    print "started $name seed $seed ($sha)"
  done ;;
wait)
  name=$1; shift
  while true; do
    left=$(ssh $host "for s in $*; do [ -f \$HOME/dev/mister/ngt/$name-s\$s/build/done ] || echo \$s; done" 2>/dev/null) || { sleep 60; continue; }
    [[ -z "$left" ]] && break
    sleep 60
  done
  for seed in "$@"; do
    dir=dev/mister/ngt/$name-s$seed
    out=$root/build/sweeps/t-$name-s$seed
    mkdir -p $out
    rsync -a "$host:$dir/build/timing-corners.tsv" "$host:$dir/build/critical-paths.rpt" "$host:$dir/build/exit.txt" \
        "$host:$dir/output_files/NGage.fit.summary" "$host:$dir/output_files/NGage.sta.summary" $out/ 2>/dev/null
    rsync -a "$host:$dir/build/timing-detail" $out/ 2>/dev/null
    print -r -- "$name seed $seed: setup by corner $(awk -F'\t' '$2=="setup"{printf "%s ", $3}' $out/timing-corners.tsv)| $(grep -i 'ALMs' $out/NGage.fit.summary | tr -s ' ') | $(tr '\n' ' ' < $out/exit.txt)"
  done ;;
paths)
  b=$1; from=$2; to=$3; n=${4:-2}
  ssh $host "cat > dev/mister/ngt/$b/tools/zz-paths.tcl" <<'TCL'
project_open NGage
create_timing_netlist
read_sdc
update_timing_netlist
set args {}
foreach {opt var} {-from NG_FROM -to NG_TO} {
    if {$::env($var) ne ""} { lappend args $opt [get_keepers -nowarn $::env($var)] }
}
foreach_in_collection path [get_timing_paths -setup -npaths $::env(NG_N) -nworst 1 {*}$args] {
    puts "PATH slack [get_path_info -slack $path]"
    set data 0
    foreach_in_collection pt [get_path_info -arrival_points $path] {
        set type [get_point_info -type $pt]
        if {$type eq "utco"} { set data 1 }
        if {!$data} { continue }
        set name ""; catch { set name [get_node_info -name [get_point_info -node $pt]] }
        set loc ""; catch { set loc [get_node_info -location [get_point_info -node $pt]] }
        set fo ""; catch { set fo [get_point_info -number_of_fanout $pt] }
        puts [format "  PT %-5s %6.3f fo=%-4s %-22s %s" $type [get_point_info -incr $pt] $fo $loc $name]
    }
}
delete_timing_netlist
project_close
TCL
  ssh $host "cd ~/dev/mister/ngt/$b && docker run --rm --user \$(id -u):\$(id -g) -e HOME=/tmp -e NG_FROM='$from' -e NG_TO='$to' -e NG_N=$n -v \$PWD:/project -w /project $image $q/quartus_sta -t tools/zz-paths.tcl 2>&1 | grep -E '^PATH|^  PT|Error'" ;;
*) print -u2 "usage: $0 start NAME REF SEED... | wait NAME SEED... | paths BUILD FROM TO [N]"; exit 1 ;;
esac
