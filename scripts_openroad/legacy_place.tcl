# Legacy per-die placement for mixed flows and native 3D DP.
# ord-place-init reads 2_floorplan.def. Its refinements and the routing-aware
# passes update <design>_3D.tmp.def/.v with 2_floorplan.sdc unchanged.
# Use ord-global-place for the standard OpenROAD flow.
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_opt_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_view.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/handoff_manager.tcl

set LOG_DIR     [_get LOG_DIR]
set RESULTS_DIR [_get RESULTS_DIR]
set stage_name [_get LEGACY_PLACE_STAGE]
switch -- $stage_name {
  place-init - place-init-upper - place-upper { set active_tier upper }
  place-init-bottom - place-bottom           { set active_tier bottom }
  default { error "Unknown legacy placement target $stage_name" }
}
set phase [string map {- _} $stage_name]
set routability [expr {$stage_name in {place-upper place-bottom}}]
set stage_paths [handoff_stage_paths $stage_name]
handoff_bind_stage_io $stage_paths
handoff_log_paths $stage_paths
load_design $DEF_IN $SDC_IN "Legacy $stage_name"

pin3d_with_tier_view $active_tier {
  if {$routability} {
    log_cmd write_verilog [file join $RESULTS_DIR "$phase.before.v"]
    set density [calculate_placement_density]
    set input_locks [pin3d_capture_placement_locks]
    log_cmd apply_tier_policy $active_tier -fixlib 1 -allow_net [pin3d_resolve_allow_net $active_tier]
    pin3d_restore_placement_locks $input_locks
    log_cmd fastroute_setup
    set gp_args {-routability_driven}
  } else {
    log_cmd apply_tier_policy $active_tier -fixlib 1 -netlist_mask 0
    set density [calculate_placement_density]
    set gp_args {}
  }
  report_legacy_tier_diagnostics $phase before
  log_cmd global_placement -density $density \
    -pad_left $::env(CELL_PAD_IN_SITES_GLOBAL_PLACEMENT) \
    -pad_right $::env(CELL_PAD_IN_SITES_GLOBAL_PLACEMENT) {*}$gp_args
  pin3d_metrics_invalidate_cache
  report_legacy_tier_diagnostics $phase after
  if {$routability} {
    log_cmd write_verilog [file join $RESULTS_DIR "$phase.after.v"]
  }
}

pin3d_clear_macro_halos
handoff_write_stage_outputs $stage_paths -copy_sdc 1 -write_image 1 -write_manifest 1
if {$routability} {
  pin3d_with_tier_view $active_tier {
    log_cmd estimate_parasitics -placement
    report_metrics 3 "global $phase" false false
  }
}
exit
