# Run after fitting: quartus_sta -t tools/timing_insight.tcl
#
# Where the failing paths run, for the slow 100C corner, with TimeQuest
# commands tools/timing_detail.tcl does not use. Into build/timing-insight/:
#   paths.tsv        the worst path of every failing endpoint: slack, clock
#                    skew, data delay, logic levels, start, end
#   hops.tsv         the same paths point by point: type (cell, ic, utco...),
#                    delay, the driver's fanout, location, node
#   skew-sample.tsv  slack and clock skew of the 20000 worst register pairs,
#                    failing or not (for the map of the spine clock regions)
#   cells.tsv        every placed cell with its location (for a floorplan)
# and into this run's log (the workflow keeps it as quartus_timing_insight.log)
# report_bottleneck's tables over up to 60000 failing paths, 40 an endpoint:
# the nodes most of them pass.
# tools/fit_insight.py reads them. It changes nothing in the build and
# reports no error for negative slack.
project_open NGage
create_timing_netlist
read_sdc
update_timing_netlist
set dir build/timing-insight
file mkdir $dir

set slow100 ""
foreach_in_collection corner [get_available_operating_conditions] {
    if {[string match -nocase "slow*100c*" [get_operating_conditions_info -display_name $corner]]} { set slow100 $corner }
}
set_operating_conditions $slow100
update_timing_netlist

# One line a path and one a point, for the worst path of each failing endpoint.
set f [open $dir/hops.tsv w]
puts $f "path\tslack\tindex\ttype\tincr\tfanout\tlocation\tnode"
set g [open $dir/paths.tsv w]
puts $g "path\tslack\tclock_skew\tdata_delay\tlevels\tfrom\tto"
set pi 0
foreach_in_collection path [get_timing_paths -setup -npaths 1000000 -nworst 1 -less_than_slack 0] {
    set slack [format %.3f [get_path_info -slack $path]]
    set skew ""; set dd ""; set lv ""
    catch { set skew [get_path_info -clock_skew $path] }
    catch { set dd [get_path_info -data_delay $path] }
    catch { set lv [get_path_info -num_logic_levels $path] }
    puts $g "$pi\t$slack\t$skew\t$dd\t$lv\t[get_node_info -name [get_path_info -from $path]]\t[get_node_info -name [get_path_info -to $path]]"
    set i 0
    foreach_in_collection pt [get_path_info -arrival_points $path] {
        set name ""; set loc ""; set fo ""
        catch { set name [get_node_info -name [get_point_info -node $pt]] }
        catch { set loc [get_point_info -location $pt] }
        catch { set fo [get_point_info -number_of_fanout $pt] }
        puts $f "$pi\t$slack\t$i\t[string tolower [get_point_info -type $pt]]\t[get_point_info -incr $pt]\t$fo\t$loc\t$name"
        incr i
    }
    incr pi
}
close $f
close $g
post_message -type info "timing insight: $pi failing endpoints, their worst paths point by point"

set g [open $dir/skew-sample.tsv w]
puts $g "slack\tclock_skew\tfrom\tto"
foreach_in_collection path [get_timing_paths -setup -npaths 20000 -nworst 1] {
    set skew ""
    catch { set skew [get_path_info -clock_skew $path] }
    puts $g "[format %.3f [get_path_info -slack $path]]\t$skew\t[get_node_info -name [get_path_info -from $path]]\t[get_node_info -name [get_path_info -to $path]]"
}
close $g

# Many paths an endpoint here, so that a midpoint shared by its paths counts.
set many [get_timing_paths -setup -npaths 60000 -nworst 40 -less_than_slack 0]
foreach metric {num_fpaths tns} {
    # (report_bottleneck writes to the log only: the table stands between these marks)
    post_message -type info "timing insight: BEGIN bottleneck $metric"
    catch { report_bottleneck -metric $metric -details -nworst 200 -stdout $many }
    post_message -type info "timing insight: END bottleneck $metric"
}

set f [open $dir/cells.tsv w]
puts $f "location\tname"
set n 0
foreach_in_collection c [get_cells -compatibility_mode *] {
    set loc ""
    catch { set loc [get_cell_info -location $c] }
    puts $f "$loc\t[get_cell_info -name $c]"
    incr n
}
close $f
post_message -type info "timing insight: $n cells with their locations"
delete_timing_netlist
project_close
