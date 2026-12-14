# Run after fitting: quartus_sta -t tools/timing_detail.tcl
#
# What tools/report_timing.tcl's worst slack does not show: how much of the
# design fails, and where. Written into build/timing-detail/:
#   totals.tsv      for each corner: worst setup slack, total negative slack
#                   and the number of failing endpoints
#   endpoints-<corner>.tsv
#                   for the two slow corners: every failing endpoint with its
#                   worst path: slack, logic levels, cell delay and wire
#                   delay of the data path, start and end
#   families.tsv    for the two slow corners and each path family below: its
#                   worst slack, failing endpoints, their slack summed, and
#                   the worst path as above (also when it meets timing)
#   points.txt      the first path point by point, to check this script
# It changes nothing in the build and reports no error for negative slack.
project_open NGage
create_timing_netlist
read_sdc
update_timing_netlist
set dir build/timing-detail
file mkdir $dir

# Path families: {name from to}; "" is anything. A pattern that matches
# nothing in this build is reported as absent.
set families {
    {dcache_valid_live   ""  {*u_data_cache|*valid_live_q*}}
    {dcache_valid_ram    ""  {*u_data_cache|*valid_rams|*}}
    {dcache_dirty_ram    ""  {*u_data_cache|*dirty_rams|*}}
    {dcache_dirty_init   ""  {*u_data_cache|*dirty_initialized_q*}}
    {dcache_data_ram     ""  {*u_data_cache|*u_cache_tag_ram|*u_data|*}}
    {dcache_lock_any     ""  {*u_data_cache|*o_lock_any*}}
    {icache_valid_live   ""  {*u_code_cache|*valid_live_q*}}
    {icache_valid_ram    ""  {*u_code_cache|*valid_rams|*}}
    {merger_address      ""  {*u_wb_merger|o_wb_adr[*]}}
    {execute_a           ""  {*u_execute|a[*]}}
    {fetch_queue         ""  {*u_fetch|queue*}}
    {return_stack        ""  {*u_predict|stack* *u_predict|ras_top*}}
    {flash_cache_ram     ""  {*ddram_flash:ddram_flash|*}}
    {from_mmu_en         {*u_cp15|o_mmu_en*}  ""}
    {from_bus_ack_err    {*upp_bus:bus|ack_q* *upp_bus:bus|err_q*}  ""}
    {decode_d2           ""  {*u_decode|d2_q*}}
    {btb_payload         ""  {*u_execute|o_btb_pc[*] *u_execute|o_btb_target[*] *u_execute|o_btb_thumb* *u_execute|o_btb_taken* *u_execute|o_btb_hit* *u_execute|o_btb_state[*] *u_execute|o_btb_kind[*]}}
    {btb_update          ""  {*u_execute|o_btb_update*}}
    {execute_redirect    ""  {*u_execute|o_redirect*}}
    {from_btb_payload    {*u_execute|o_btb_pc[*] *u_execute|o_btb_target[*] *u_execute|o_btb_thumb* *u_execute|o_btb_taken* *u_execute|o_btb_hit* *u_execute|o_btb_state[*] *u_execute|o_btb_kind[*]} ""}
    {from_mdi_control    {*upp_mdi:mdi|control[*]}  ""}
    {from_mdi_running    {*upp_mdi:mdi|running_q*}  ""}
    {mdi_state           ""  {*upp_mdi:mdi|state*}}
    {pcm_facc            ""  {*upp_pcm:pcm|facc[*]}}
    {from_arb_gnt        {*wb_arb2:*|gnt*}  ""}
    {bus_dat_q           ""  {*upp_bus:bus|dat_q[*]}}
    {bus_fe              ""  {*upp_bus:bus|fe_*}}
}

set first 1
# Logic levels, cell delay and wire delay of a path's data part: what
# follows the start register's clock-to-output point.
proc path_stats {path} {
    global first dir
    set pts {}
    foreach_in_collection pt [get_path_info -arrival_points $path] {
        set name ""
        catch { set name [get_node_info -name [get_point_info -node $pt]] }
        lappend pts [list [string tolower [get_point_info -type $pt]] [get_point_info -incr $pt] $name]
    }
    if {$first} {
        set first 0
        set f [open $dir/points.txt w]
        foreach p $pts { puts $f [join $p "\t"] }
        close $f
    }
    set start -1
    for {set i 0} {$i < [llength $pts]} {incr i} {
        if {[lindex $pts $i 0] eq "utco"} { set start $i }
    }
    if {$start < 0} {
        # no clock-to-output point (never seen): take everything after the
        # last point that names the start node
        set from [get_node_info -name [get_path_info -from $path]]
        for {set i 0} {$i < [llength $pts]} {incr i} {
            if {[lindex $pts $i 2] eq $from} { set start $i }
        }
    }
    set cell 0.0; set ic 0.0; set levels 0
    for {set i [expr {$start + 1}]} {$i < [llength $pts]} {incr i} {
        set type [lindex $pts $i 0]; set d [lindex $pts $i 1]
        if {$type eq "cell"} { set cell [expr {$cell + $d}]; incr levels }
        if {$type eq "ic"} { set ic [expr {$ic + $d}] }
    }
    # the start register's own output and the end register's input are
    # cells of the list but not levels of logic
    return [list [expr {$levels > 2 ? $levels - 2 : 0}] [format %.3f $cell] [format %.3f $ic]]
}
proc path_line {path} {
    return [join [concat [format %.3f [get_path_info -slack $path]] [path_stats $path] \
        [list [get_node_info -name [get_path_info -from $path]] [get_node_info -name [get_path_info -to $path]]]] "\t"]
}
proc tag {name} {
    return [string trim [regsub -all {[^a-z0-9]+} [string tolower $name] -] -]
}

set totals [open $dir/totals.tsv w]
puts $totals "corner\tworst_setup_ns\ttns_ns\tfailing_endpoints"
set fam [open $dir/families.tsv w]
puts $fam "corner\tfamily\tworst_ns\tfailing_endpoints\ttns_ns\tlevels\tcell_ns\twire_ns\tfrom\tto"
foreach_in_collection corner [get_available_operating_conditions] {
    set_operating_conditions $corner
    update_timing_netlist
    set name [get_operating_conditions_info -display_name $corner]
    set slow [string match -nocase "slow*" $name]
    set n 0; set tns 0.0; set worst ""
    if {$slow} {
        set ep [open $dir/endpoints-[tag $name].tsv w]
        puts $ep "slack_ns\tlevels\tcell_ns\twire_ns\tfrom\tto"
    }
    foreach_in_collection path [get_timing_paths -setup -npaths 1000000 -nworst 1 -less_than_slack 0] {
        set slack [get_path_info -slack $path]
        incr n; set tns [expr {$tns + $slack}]
        if {$worst eq "" || $slack < $worst} { set worst $slack }
        if {$slow} { puts $ep [path_line $path] }
    }
    if {$slow} { close $ep }
    if {$worst eq ""} {
        foreach_in_collection path [get_timing_paths -setup -npaths 1] { set worst [get_path_info -slack $path] }
    }
    puts $totals "$name\t[format %.3f $worst]\t[format %.3f $tns]\t$n"
    post_message -type info "$name: setup $worst ns, total negative slack $tns ns, $n failing endpoints"
    if {!$slow} { continue }
    foreach f $families {
        lassign $f fname from to
        set args {}
        set absent 0
        foreach {opt pat} [list -from $from -to $to] {
            if {$pat eq ""} { continue }
            set c [get_keepers -nowarn $pat]
            if {[get_collection_size $c] == 0} { set absent 1 } else { lappend args $opt $c }
        }
        if {$absent} { puts $fam "$name\t$fname\tabsent"; continue }
        set fn 0; set ftns 0.0
        foreach_in_collection path [get_timing_paths -setup -npaths 1000000 -nworst 1 -less_than_slack 0 {*}$args] {
            incr fn; set ftns [expr {$ftns + [get_path_info -slack $path]}]
        }
        set line "none"
        foreach_in_collection path [get_timing_paths -setup -npaths 1 {*}$args] {
            set line "[format %.3f [get_path_info -slack $path]]\t$fn\t[format %.3f $ftns]\t[join [lrange [split [path_line $path] "\t"] 1 end] "\t"]"
        }
        puts $fam "$name\t$fname\t$line"
    }
}
close $totals
close $fam
delete_timing_netlist
project_close
