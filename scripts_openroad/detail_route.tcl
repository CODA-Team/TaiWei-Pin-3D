# ============================================================
# detail_route.tcl
# Route the full stack from global guides, with optional antenna repair.
# Input:  5_1_grt.odb, 5_1_grt.sdc.
# Output: 5_route.odb/.def/.v/.sdc, DRC/antenna reports and routing image.
# DETAILED_ROUTE_ARGS replaces the generated DRT tuning options.
# The stage owns -output_drc and -output_maze, including abbreviated forms.
# MAX_REPAIR_ANTENNAS_ITER_DRT=0 (default) skips antenna repair.
# SKIP_DRT_REPAIR=1 disables antenna and optional PDN via repair.
# ANTENNAS gates the post-route loop. PDN_VIAS gates -repair_pdn_vias.
# Routing, antenna checks and DRC reporting always run.
# A complete route is required. The DRC count is reported separately.
# ============================================================

# 1. Load utilities
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/pdn_macro_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_view.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl

# Separate the subset of DRT options understood by standalone pin_access.
# Use the native option names so {list values} and aliases parse as in DRT.
proc pin3d_drt_access_options {route_args} {
  sta::parse_key_args "DETAILED_ROUTE_ARGS" route_args opts \
    {-output_maze -output_drc -output_guide_coverage -db_process_node \
     -droute_end_iter -via_in_pin_bottom_layer -via_in_pin_top_layer \
     -via_access_layer -or_seed -or_k -bottom_routing_layer \
     -top_routing_layer -verbose -remote_host -remote_port -shared_volume \
     -cloud_size -min_access_points -repair_pdn_vias -drc_report_iter_step} \
    flags {-disable_via_gen -distributed -clean_patches -no_pin_access \
           -single_step_dr -save_guide_updates}
  sta::check_argc_eq0 "DETAILED_ROUTE_ARGS" $route_args
  foreach key {-output_drc -output_maze} {
    if {[info exists opts($key)]} {
      error "DETAILED_ROUTE_ARGS cannot override the stage's $key path"
    }
  }
  set access_args {}
  if {[info exists flags(-distributed)]} {
    lappend access_args -distributed
  }
  foreach key {-db_process_node -via_access_layer -via_in_pin_bottom_layer \
               -via_in_pin_top_layer -min_access_points -verbose \
               -remote_host -remote_port -shared_volume -cloud_size} {
    if {[info exists opts($key)]} {
      lappend access_args $key $opts($key)
    }
  }
  return [dict create skip [info exists flags(-no_pin_access)] args $access_args]
}

# Mirrored upper-tier pin access must see the signal range, while guide
# reconstruction may additionally require the terminal layer.
proc pin3d_drt_refresh_access {signal_range reload_range access_args} {
  log_cmd set_routing_layers -signal $signal_range
  log_cmd pin_access {*}$access_args
  log_cmd set_routing_layers -signal $reload_range
}

# 2. Define stage files and options
set LOG_DIR       [_get LOG_DIR]
set RESULTS_DIR   [_get RESULTS_DIR]
set REPORTS_DIR   [_get REPORTS_DIR]
set IMAGES_DIR    [file join $REPORTS_DIR images]
set stage_name    route-detail
set ODB_IN        [file join $RESULTS_DIR 5_1_grt.odb]
set SDC_IN        [file join $RESULTS_DIR 5_1_grt.sdc]
set ODB_OUT       [file join $RESULTS_DIR 5_route.odb]
set DEF_OUT       [file join $RESULTS_DIR 5_route.def]
set V_OUT         [file join $RESULTS_DIR 5_route.v]
set SDC_OUT       [file join $RESULTS_DIR 5_route.sdc]
set DRC_REPORT    [file join $REPORTS_DIR 5_route_drc.rpt]
set DRC_COUNT_OUT [file join $REPORTS_DIR 5_route_drc_count.txt]
set ANTENNA_OUT   [file join $REPORTS_DIR drt_antennas.log]
set MAZE_LOG      [file join $RESULTS_DIR maze.log]

set skip_repair [stage_skip_repair SKIP_DRT_REPAIR]
set skip_pdn_vias [repair_step_skipped SKIP_DRT_REPAIR_PDN_VIAS $skip_repair]
set skip_antennas [repair_step_skipped SKIP_DRT_REPAIR_ANTENNAS $skip_repair]
set route_args [get_env_args DETAILED_ROUTE_ARGS]
if {[llength $route_args] == 0} {
  append_env_var route_args DB_PROCESS_NODE -db_process_node 1
  # OR_K affects net ordering only when an experiment also enables a seed.
  append_env_var route_args OR_K -or_k 1
  lappend route_args -droute_end_iter [_get DETAILED_ROUTE_END_ITERATION 20] \
    -verbose 1 -drc_report_iter_step 5
}
set access [pin3d_drt_access_options $route_args]
if {$skip_pdn_vias} {
  set route_args [omit_repair_option $route_args -repair_pdn_vias]
}
set route_args [list -output_drc $DRC_REPORT -output_maze $MAZE_LOG {*}$route_args]
set antenna_rounds [_get MAX_REPAIR_ANTENNAS_ITER_DRT 0]
if {$skip_antennas} {
  set antenna_rounds 0
}
if {![string is integer -strict $antenna_rounds] || $antenna_rounds < 0} {
  error "MAX_REPAIR_ANTENNAS_ITER_DRT must be a non-negative integer"
}

# 3. Load the completed GRT checkpoint.
utl::set_metrics_stage "detailedroute__{}"
if {[file exists [file rootname $ODB_IN].incomplete]} {
  error "The latest global routing run did not complete for $ODB_IN"
}
load_design $ODB_IN $SDC_IN "Start detailed route"
set owner_tier [or_cts_owner_tier]
pin3d_with_tier_view $owner_tier {
  log_cmd apply_tier_policy $owner_tier -fixlib 1 -netlist_mask 0 -rebuild_rows 1
}
report_detailed_route_metrics before
set_propagated_clock [all_clocks]

# 4. Prepare pin access on the final placement before any guide-range change.
# Without a reload range, detailed_route performs its native pin access step.
set refresh_access_before_reload 0
set reload_top [_get PIN3D_GRT_RELOAD_MAX_ROUTING_LAYER]
if {$reload_top ne ""} {
  set signal_range [_get MIN_ROUTING_LAYER]-[_get MAX_ROUTING_LAYER]
  set reload_range [_get MIN_ROUTING_LAYER]-$reload_top
  if {[dict get $access skip]} {
    log_cmd set_routing_layers -signal $reload_range
  } else {
    set access_args [dict get $access args]
    pin3d_drt_refresh_access $signal_range $reload_range $access_args
    set refresh_access_before_reload 1
    lappend route_args -no_pin_access
  }
}
if {![grt::have_routes]} {
  error "Global routing failed; inspect [file join $REPORTS_DIR congestion.rpt]"
}

# 5. Route, then optionally repair antennas and reroute the affected design.
log_cmd detailed_route {*}$route_args
if {$antenna_rounds > 0} {
  if {[log_cmd repair_antennas]} {
    pin3d_connect_existing_stdcell_pg
    if {$refresh_access_before_reload} {
      pin3d_drt_refresh_access $signal_range $reload_range $access_args
    }
    log_cmd detailed_route {*}$route_args
  }
  for {set iter 1} {[check_antennas] && $iter < $antenna_rounds} {incr iter} {
    log_cmd repair_antennas
    pin3d_connect_existing_stdcell_pg
    if {$refresh_access_before_reload} {
      pin3d_drt_refresh_access $signal_range $reload_range $access_args
    }
    log_cmd detailed_route {*}$route_args
  }
} else {
  utl::metric_int "antenna_diodes_count" -1
}
source_env_var_if_exists POST_DETAIL_ROUTE_TCL

# 6. Record the full DRC count and require complete routing.
# The marker text report is capped independently of the full violation count.
set drc_count [detailed_route_num_drvs]
set drc_count_file [open $DRC_COUNT_OUT w]
puts $drc_count_file $drc_count
close $drc_count_file
puts "INFO(OR): detailed route DRC count=$drc_count"
log_cmd check_antennas -report_file $ANTENNA_OUT
if {![design_is_routed]} {
  error "Design has unrouted nets"
}

# 7. Report guide-based RC metrics and publish the detailed-wire checkpoint.
# Final Report extracts routed RC when the platform provides an RCX deck.
report_detailed_route_metrics after
if {![env_var_equals SKIP_REPORT_METRICS 1]} {
  log_cmd estimate_parasitics -global_routing
  report_metrics 5 detail_route true false
}
pin3d_clear_macro_halos
log_cmd write_db $ODB_OUT
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
log_cmd write_sdc $SDC_OUT
pin3d_save_stage_image [file join $IMAGES_DIR 5_route_routing.webp] routing

pin3d_record_stage $ODB_IN global_route_estimate

exit
