# ============================================================
# detail_route.tcl
# Run the OpenROAD detailed routing stage.
# ============================================================

# Core setup
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/handoff_manager.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/pdn_macro_utils.tcl

# Environment directories
set LOG_DIR       [_get LOG_DIR]
set RESULTS_DIR   [_get RESULTS_DIR]
set REPORTS_DIR   [_get REPORTS_DIR]
set OBJECTS_DIR   [_get OBJECTS_DIR]

# Stage handoff
set stage_name "route-detail"
# Inputs : 5_1_grt.odb / 5_1_grt.sdc
# Outputs: 5_route.def / 5_route.v / 5_route.sdc / 5_route.odb
set stage_paths [handoff_stage_paths $stage_name $RESULTS_DIR $OBJECTS_DIR $LOG_DIR]
handoff_bind_stage_io $stage_paths

# Additional setup
handoff_log_paths $stage_paths
utl::set_metrics_stage "detailedroute__{}"
if {[file exists [file rootname $ODB_IN].incomplete]} {
  error "The latest global routing run did not complete for $ODB_IN."
}
load_design $ODB_IN $SDC_IN "Start detailed route"
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
set before_report [file join $LOG_DIR "5_route.before.nets"]
set after_report [file join $LOG_DIR "5_route.after.nets"]
set summary_report [file join $LOG_DIR "5_route.cross_tier.summary.rpt"]
set clock_before_report [file join $LOG_DIR "5_route.clock.before.nets"]
set clock_after_report [file join $LOG_DIR "5_route.clock.after.nets"]
set clock_summary_report [file join $LOG_DIR "5_route.clock.cross_tier.summary.rpt"]
apply_tier_policy [or_cts_owner_tier] -fixlib 1 -allow_net all 
report_cross_tier_snapshot $before_report -label "route before"
report_cross_tier_snapshot $clock_before_report -label "route clock before" -clock_only 1

# A routed ODB can contain short pin-access guide stubs on a terminal routing
# layer just outside the global-routing range.  The mirrored Nangate45 stack,
# for example, routes signals on M2-M2_m but upper-die pins live on M1_m.  GRT
# must include that terminal layer while reconstructing edge usage from the
# persisted guides; otherwise grt::have_routes rejects the M1_m stub as layer
# 19 when its FastRoute grid only spans layers 1-18.  This widens only the
# detail-stage guide reload and leaves the global-route range unchanged.
if {[env_var_exists_and_non_empty PIN3D_GRT_RELOAD_MAX_ROUTING_LAYER]} {
  set reload_min_layer [_get MIN_ROUTING_LAYER]
  set reload_max_layer $::env(PIN3D_GRT_RELOAD_MAX_ROUTING_LAYER)
  puts "INFO(OR): Expanding GRT guide-reload layers to ${reload_min_layer}-${reload_max_layer}"
  set_routing_layers -signal ${reload_min_layer}-${reload_max_layer}
}

if {![grt::have_routes]} {
  error "Global routing failed, run `make gui_grt` and inspect $::global_route_congestion_report"
}

set_propagated_clock [all_clocks]

set additional_args ""
if {![info exists ::env(OR_K)]} {
  set ::env(OR_K) 1.0
}
if {![info exists ::env(DETAILED_ROUTE_END_ITERATION)]} {
  set ::env(DETAILED_ROUTE_END_ITERATION) 20
}
append_env_var additional_args DB_PROCESS_NODE -db_process_node 1
append_env_var additional_args OR_K -or_k 1
append_env_var additional_args DETAILED_ROUTE_END_ITERATION -droute_end_iter 1
# GRT repair may resize, insert or move cells after its earlier pin_access.
# Recompute access patterns for the final placement before DRT consumes them.
append additional_args " -verbose 1"

set arguments [expr {
  [env_var_exists_and_non_empty DETAILED_ROUTE_ARGS] ? $::env(DETAILED_ROUTE_ARGS) :
  [concat $additional_args {-drc_report_iter_step 5}]
}]
puts "Detailed route arguments: $arguments"

set all_args [concat [list \
  -output_drc $::env(REPORTS_DIR)/5_route_drc.rpt \
  -output_maze $::env(RESULTS_DIR)/maze.log] \
  $arguments]

log_cmd detailed_route {*}$all_args

if {
  ![env_var_equals SKIP_ANTENNA_REPAIR_POST_DRT 1] &&
  [env_var_exists_and_non_empty MAX_REPAIR_ANTENNAS_ITER_DRT]
} {
  set repair_antennas_iters 1
  if {[repair_antennas]} {
    pin3d_connect_existing_stdcell_pg
    detailed_route {*}$all_args
  }
  while {[check_antennas] && $repair_antennas_iters < $::env(MAX_REPAIR_ANTENNAS_ITER_DRT)} {
    repair_antennas
    pin3d_connect_existing_stdcell_pg
    detailed_route {*}$all_args
    incr repair_antennas_iters
  }
} else {
  utl::metric_int "antenna_diodes_count" -1
}

source_env_var_if_exists POST_DETAIL_ROUTE_TCL

# The text marker report is capped per violation type. Preserve the full count.
set drc_count_file [open [file join $REPORTS_DIR "5_route_drc_count.txt"] w]
puts $drc_count_file [detailed_route_num_drvs]
close $drc_count_file
check_antennas -report_file $env(REPORTS_DIR)/drt_antennas.log

if {![design_is_routed]} {
  error "Design has unrouted nets."
}

set split_topology_status [pin3d_validate_and_repair_split_topology \
  5_route $LOG_DIR $RESULTS_DIR 0]
if {[dict get $split_topology_status violated] > 0} {
  error "Post-route dual-boundary validation found [dict get $split_topology_status violated] invalid topology record(s); see 5_route.split_topology.summary.rpt"
}

pin3d_metrics_invalidate_cache
report_cross_tier_transition $summary_report $before_report $after_report -label "route"
report_cross_tier_transition $clock_summary_report $clock_before_report $clock_after_report -label "route clock" -clock_only 1

handoff_write_stage_outputs $stage_paths \
  -write_db 1 \
  -write_def 1 \
  -write_verilog 1 \
  -write_sdc 1 \
  -write_manifest 1

exit
