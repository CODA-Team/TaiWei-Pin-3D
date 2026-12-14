# Standalone 2D backend (ord-2d_flow, config2d.mk).
# Input: 2_2_floorplan_io.def and 1_synth.sdc. Output: 5_route.* and 5_2_route.odb.
# Use the same repair switches as the corresponding 3D-flow stages.
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/opt_lg_design.tcl

proc save_2d_stage {stage_name} {
  set result_base [file join $::env(RESULTS_DIR) $stage_name]
  set image_path [file join $::env(LOG_DIR) "${stage_name}.webp"]

  puts "INFO(OR): Saving 2D stage '$stage_name'"
  write_db "${result_base}.odb"
  write_def "${result_base}.def"
  write_verilog "${result_base}.v"
  write_sdc -no_timestamp "${result_base}.sdc"

  set display_ok [expr {[info exists ::env(DISPLAY)] && $::env(DISPLAY) ne ""}]
  set qt_offscreen [expr {
    [info exists ::env(QT_QPA_PLATFORM)] &&
    $::env(QT_QPA_PLATFORM) eq "offscreen"
  }]
  if {$display_ok || $qt_offscreen} {
    if {[catch {save_image -resolution 0.1 $image_path} image_error]} {
      puts "WARN(OR): failed to write 2D stage image $image_path : $image_error"
    }
  } else {
    puts "INFO(OR): skip 2D stage image $image_path in headless mode"
  }
}

proc legalize_inserted_cells {stage_name} {
  puts "INFO(OR): Legalizing cells inserted during $stage_name"
  set dpl_args {}
  if {[info exists ::env(PLATFORM)] && $::env(PLATFORM) eq "asap7"} {
    set dpl_args [list -max_displacement {100 100}]
  }

  set failed [catch {log_cmd detailed_placement {*}$dpl_args} message options]
  if {$failed} {
    if {![string match "*DPL-0036*" $message]} {
      return -options $options $message
    }
    # Keep the original DPL diagnostic even if the retry fails inside a
    # different command. Utilization is measured after the repair.
    set utilization [format "%.2f%%" [expr {100 * [rsz::utilization]}]]
    set failure "$message during $stage_name (utilization=$utilization)"
    puts "WARN(OR): $failure"
    puts "INFO(OR): Running improve_placement before strict legalization retry"
    try {
      log_cmd improve_placement
      log_cmd optimize_mirroring
      log_cmd detailed_placement {*}$dpl_args
    } on error {retry_error retry_options} {
      return -options $retry_options "$failure. Legalization retry failed: $retry_error"
    }
  }
  check_placement -verbose
}

set DEF_IN 2_2_floorplan_io.def

load_design $DEF_IN 1_synth.sdc "start 2D flow from start"
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl

source $::env(OPENROAD_SCRIPTS_DIR)/io_place.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/place_macro_util.tcl
save_2d_stage 2_5_floorplan_macro

if {[env_var_exists_and_non_empty TAPCELL_TCL]} {
  source $::env(TAPCELL_TCL)
} else {
  cut_rows
}

log_cmd source $::env(PDN_TCL)
log_cmd pdngen
source_env_var_if_exists POST_PDN_TCL
save_2d_stage 2_floorplan

# Placement. GPL can call the resizer before explicit timing/tie repair.
set skip_opt [stage_skip_repair SKIP_2D_OPT_REPAIR]
set skip_design [repair_step_skipped SKIP_2D_OPT_REPAIR_DESIGN $skip_opt]
set skip_timing [repair_step_skipped SKIP_2D_OPT_REPAIR_TIMING $skip_opt \
  [expr {![legacy_repair_flag OPENROAD_OPT_LG_ENABLE_REPAIR_DESIGN 1]}]]
set skip_ties [repair_step_skipped SKIP_2D_OPT_REPAIR_TIE_FANOUT $skip_opt \
  [expr {![legacy_repair_flag OPENROAD_OPT_LG_ENABLE_TIE_FANOUT 1]}]]
set place_density [calculate_placement_density]
log_cmd fastroute_setup
set global_placement_args {-routability_driven}
if {!$skip_design} {
  lappend global_placement_args -timing_driven -keep_resize_below_overflow 1
}
log_cmd global_placement -density $place_density \
    -skip_initial_place \
    -pad_left $::env(CELL_PAD_IN_SITES_GLOBAL_PLACEMENT) \
    -pad_right $::env(CELL_PAD_IN_SITES_GLOBAL_PLACEMENT) \
    {*}$global_placement_args

estimate_parasitics -placement
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
report_metrics 3 "global place" false false
save_2d_stage 3_3_place_gpl

legacy_opt_lg_design $skip_timing $skip_ties
report_metrics 3 "detailed place_upper" true false
save_2d_stage 3_place

# Clock-tree construction and post-CTS optimization are independently gated.
set skip_owner [stage_skip_repair SKIP_CTS_OWNER_REPAIR]
set skip_inverters [repair_step_skipped SKIP_CTS_OWNER_REPAIR_CLOCK_INVERTERS $skip_owner]
set skip_tree_repair [repair_step_skipped SKIP_CTS_OWNER_REPAIR_CLOCK_NETS $skip_owner]
set skip_post [stage_skip_repair SKIP_CTS_POST_REPAIR]
set skip_clock_nets [repair_step_skipped SKIP_CTS_POST_REPAIR_CLOCK_NETS $skip_post]
# Standalone 2D has historically omitted data timing repair by default.
set skip_timing [repair_step_skipped SKIP_CTS_POST_REPAIR_TIMING $skip_post \
  [legacy_repair_flag SKIP_CTS_REPAIR_TIMING 1]]
if {!$skip_inverters} { log_cmd repair_clock_inverters }

set cts_args [list \
  -sink_clustering_enable \
  -repair_clock_nets \
  -root_buf $::env(CTS_BUF_CELL) \
  -buf_list $::env(CTS_BUF_CELL)
  ]

append_env_var cts_args CTS_BUF_DISTANCE -distance_between_buffers 1
append_env_var cts_args CTS_CLUSTER_SIZE -sink_clustering_size 1
append_env_var cts_args CTS_CLUSTER_DIAMETER -sink_clustering_max_diameter 1
append_env_var cts_args CTS_BUF_LIST -buf_list 1
append_env_var cts_args CTS_LIB_NAME -library 1


if { [env_var_exists_and_non_empty CTS_ARGS] } {
  set cts_args [get_env_args CTS_ARGS]
}
if {$skip_tree_repair} {
  set cts_args [omit_repair_option $cts_args -repair_clock_nets]
}

log_cmd clock_tree_synthesis {*}$cts_args

utl::push_metrics_stage "cts__{}__pre_repair_timing"
estimate_parasitics -placement
utl::pop_metrics_stage
save_2d_stage 4_0_cts

set_placement_padding -global \
  -left $::env(CELL_PAD_IN_SITES_DETAIL_PLACEMENT) \
  -right $::env(CELL_PAD_IN_SITES_DETAIL_PLACEMENT)

# CTS leaves a long wire from the pad to the clock tree root.
if {!$skip_clock_nets} { log_cmd repair_clock_nets }

# place clock buffers
legalize_inserted_cells post_cts

estimate_parasitics -placement

if {!$skip_timing} {
  repair_timing_helper
  legalize_inserted_cells post_cts_timing
}

source_env_var_if_exists POST_CTS_TCL
save_2d_stage 4_cts

# Initial route, followed by one incremental reroute per enabled repair phase.
set skip_grt [stage_skip_repair SKIP_GRT_REPAIR]
set skip_design [repair_step_skipped SKIP_GRT_REPAIR_DESIGN $skip_grt]
set skip_timing [repair_step_skipped SKIP_GRT_REPAIR_TIMING $skip_grt]
set skip_setup [repair_step_skipped SKIP_GRT_REPAIR_SETUP $skip_timing]
set skip_hold [repair_step_skipped SKIP_GRT_REPAIR_HOLD $skip_timing]

source_env_var_if_exists PRE_GLOBAL_ROUTE_TCL
log_cmd source $::env(FASTROUTE_TCL)
log_cmd pin_access
set route_args [global_route_args]
# GRT resets resistance awareness on each call. Keep other 2D overrides
# on the initial pass, as before.
set incremental_route_args {}
if {"-resistance_aware" in $route_args} { lappend incremental_route_args -resistance_aware }
try {
  log_cmd global_route -congestion_report_file $global_route_congestion_report {*}$route_args
} on error {message options} {
  catch {write_db $::env(RESULTS_DIR)/5_1_grt-failed.odb}
  if {[_get GENERATE_ARTIFACTS_ON_FAILURE 1]} {
    catch {write_sdc -no_timestamp $::env(RESULTS_DIR)/5_1_grt-failed.sdc}
  }
  return -options $options $message
}

set padding $::env(CELL_PAD_IN_SITES_DETAIL_PLACEMENT)
log_cmd set_placement_padding -global -left $padding -right $padding
set_propagated_clock [all_clocks]
log_cmd estimate_parasitics -global_routing
if {[env_var_exists_and_non_empty DONT_USE_CELLS]} {
  set_dont_use $::env(DONT_USE_CELLS)
}
if {!$skip_design} {
  log_cmd repair_design {*}[repair_design_args] {*}[get_env_args REPAIR_DESIGN_ARGS]
  log_cmd global_route {*}$incremental_route_args -start_incremental
  legalize_inserted_cells post_repair_design
  log_cmd global_route {*}$incremental_route_args -end_incremental \
    -congestion_report_file $::env(REPORTS_DIR)/congestion_post_repair_design.rpt
}
if {!$skip_setup || !$skip_hold} {
  log_cmd estimate_parasitics -global_routing
  # Preserve the original combined call when both modes are enabled.
  set timing_args {}
  if {$skip_setup} { lappend timing_args -hold }
  if {$skip_hold}  { lappend timing_args -setup }
  repair_timing_helper {*}$timing_args
  log_cmd global_route {*}$incremental_route_args -start_incremental
  legalize_inserted_cells post_repair_timing
  log_cmd global_route {*}$incremental_route_args -end_incremental \
    -congestion_report_file $::env(REPORTS_DIR)/congestion_post_repair_timing.rpt
}
log_cmd estimate_parasitics -global_routing
source $::env(OPENROAD_SCRIPTS_DIR)/write_ref_sdc.tcl
write_ref_sdc [file join $::env(RESULTS_DIR) updated_clks.sdc]
log_cmd write_guides $::env(RESULTS_DIR)/route.guide
save_2d_stage 5_1_grt

# Detailed routing. Native iterations and checks are independent of repair.
set_propagated_clock [all_clocks]
set skip_drt [stage_skip_repair SKIP_DRT_REPAIR]
set skip_vias [repair_step_skipped SKIP_DRT_REPAIR_PDN_VIAS $skip_drt]
set skip_antennas [repair_step_skipped SKIP_DRT_REPAIR_ANTENNAS $skip_drt]
set arguments [get_env_args DETAILED_ROUTE_ARGS]
if {![llength $arguments]} {
  append_env_var arguments DB_PROCESS_NODE -db_process_node 1
  lappend arguments -or_k [_get OR_K 1.0] -droute_end_iter [_get DETAILED_ROUTE_END_ITERATION 20] \
    -verbose 1 -no_pin_access -drc_report_iter_step 5
}
if {$skip_vias} {
  set arguments [omit_repair_option $arguments -repair_pdn_vias]
}
set antenna_rounds [_get MAX_REPAIR_ANTENNAS_ITER_DRT 0]
if {$skip_antennas} { set antenna_rounds 0 }
if {![string is integer -strict $antenna_rounds] || $antenna_rounds < 0} {
  error "MAX_REPAIR_ANTENNAS_ITER_DRT must be a non-negative integer"
}
set all_args [concat [list \
  -output_drc $::env(REPORTS_DIR)/5_route_drc.rpt \
  -output_maze $::env(RESULTS_DIR)/maze.log] \
  $arguments]

log_cmd detailed_route {*}$all_args

if {$antenna_rounds > 0} {
  if {[log_cmd repair_antennas]} {
    log_cmd detailed_route {*}$all_args
  }
  for {set iter 1} {$iter < $antenna_rounds && [check_antennas]} {incr iter} {
    log_cmd repair_antennas
    log_cmd detailed_route {*}$all_args
  }
} else {
  utl::metric_int "antenna_diodes_count" -1
}

source_env_var_if_exists POST_DETAIL_ROUTE_TCL

log_cmd check_antennas -report_file $env(REPORTS_DIR)/drt_antennas.log

if { ![design_is_routed] } {
  error "Design has unrouted nets."
}

# report_metrics 5 "detailed route"
save_2d_stage 5_route
file copy -force \
  $::env(RESULTS_DIR)/5_route.odb \
  $::env(RESULTS_DIR)/5_2_route.odb

exit
