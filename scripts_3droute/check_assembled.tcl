# Independently reload the assembled full stack before public publication.
# DRC covers both dies and added HBT vias. RCX invokes OpenDB orderWires,
# whose isDisconnected flag checks actual metal connectivity of parent nets.
source $::env(F3DGR_CHECK_CONFIG)
file mkdir $f3dgr_check_dir
if {![info exists record_route]} { set record_route 0 }
if {$record_route} {
  source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
  source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
  incr ::pin3d_stage_start -$route_elapsed_ms
  set ::env(LEF_FILES) $f3dgr_check_lefs
  source $::env(OPENROAD_SCRIPTS_DIR)/read_liberty.tcl
  set SDC_IN [file rootname $route_cts].sdc
  set SDC_OUT [file rootname $f3dgr_check_def].sdc
}
set original_dir [pwd]
cd $f3dgr_check_dir
foreach lef $f3dgr_check_lefs { read_lef $lef }
read_def $f3dgr_check_def
set block [ord::get_db_block]
if {![design_is_routed]} { error "Assembled F3DGR checkpoint has unrouted nets" }
set grid [$block getGCellGrid]
if {![llength [info commands ::drt::check_drc]] || $grid in {"" NULL} ||
    [$grid getNumGridPatternsX] != 1 || [$grid getNumGridPatternsY] != 1} {
  error "Assembled F3DGR verification requires drt::check_drc and a regular GCELLGRID"
}
set report [file join $f3dgr_check_dir drc.rpt]
drt::check_drc -output_file $report -marker_name F3DGRAssembledCheck
set category [$block findMarkerCategory F3DGRAssembledCheck]
if {$category in {"" NULL} || [$category getSource] ne "DRT" || ![file isfile $report]} {
  error "Assembled DRC did not produce a verified report and marker category"
}
set count [$category getMarkerCount]
if {$count == 0 && [file size $report] != 0} {
  error "DRC report and marker count disagree"
}
define_process_corner -ext_model_index 0 X
extract_parasitics -ext_model_file $f3dgr_check_rcx
set multi 0
set disconnected 0
set unordered 0
foreach net [$block getNets] {
  if {[$net isSpecial]} { continue }
  if {[expr {[$net getBTermCount] + [llength [$net getITerms]]}] <= 1} { continue }
  incr multi
  if {![$net isWireOrdered]} {
    incr unordered
    puts "F3DGR_UNORDERED [list [$net getName]]"
  }
  if {[$net isDisconnected]} {
    incr disconnected
    puts "F3DGR_DISCONNECTED [list [$net getName]]"
  }
}
set connected [expr {$disconnected == 0 && $unordered == 0}]
set status [open [file join $f3dgr_check_dir status.json] w]
puts $status "{\"connected\": [expr {$connected ? {true} : {false}}], \"drc_count\": $count, \"multi_pin_nets\": $multi, \"disconnected_nets\": $disconnected, \"unordered_nets\": $unordered}"
close $status
if {!$connected} { error "Assembled F3DGR wires are disconnected or unordered" }
if {$record_route} {
  # Sample only the restored parent nets after the independent DEF checks.
  # Reuse the extraction above and keep the intermediate SPEF private.
  cd $original_dir
  read_sdc $SDC_OUT
  if {[file exists $::env(PLATFORM_DIR)/derate.tcl]} { source $::env(PLATFORM_DIR)/derate.tcl }
  source $::env(SET_RC_TCL)
  set_propagated_clock [all_clocks]
  set drc_count $count
  if {[env_var_equals WRITE_STAGE_METRICS 1] && ![env_var_equals SKIP_REPORT_METRICS 1]} {
    set route_spef [file join $f3dgr_check_dir 5_route.spef]
    write_spef $route_spef
    read_spef $route_spef
    # OpenSTA allocates the ERC checkers lazily. As in report_metrics,
    # initialize them before sampling numeric violation counts.
    report_check_types -max_slew -max_capacitance -max_fanout -violators > [file join $f3dgr_check_dir erc.rpt]
    report_power_with_inputs [file join $f3dgr_check_dir power.rpt]
    pin3d_capture_metrics
  }
  pin3d_record_stage $route_cts extracted_spef
}
puts "F3DGR_ASSEMBLED_CHECK_COMPLETE"
