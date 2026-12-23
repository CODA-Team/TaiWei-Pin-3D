# Legacy ord-legalize-upper / ord-legalize-bottom for mixed flows.
# Update <design>_3D.lg.def/.v and publish 3_place.def/.v/.sdc.
# The standard flow uses ord-legalize followed by ord-design-opt.
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_opt_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_view.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/handoff_manager.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/opt_lg_design.tcl

# The legacy commands run timing repair, unlike ord-design-opt's repair_design.
set skip_repair [stage_skip_repair SKIP_DESIGN_OPT_REPAIR]
set skip_timing [repair_step_skipped SKIP_DESIGN_OPT_REPAIR_TIMING $skip_repair \
  [expr {![legacy_repair_flag OPENROAD_OPT_LG_ENABLE_REPAIR_DESIGN 1]}]]
set skip_ties [repair_step_skipped SKIP_DESIGN_OPT_REPAIR_TIE_FANOUT $skip_repair \
  [expr {![legacy_repair_flag OPENROAD_OPT_LG_ENABLE_TIE_FANOUT 1]}]]

set LOG_DIR     [_get LOG_DIR]
set RESULTS_DIR [_get RESULTS_DIR]
set active_tier [_get LEGACY_LEGALIZE_TIER]
if {$active_tier ni {upper bottom}} { error "Expected LEGACY_LEGALIZE_TIER=upper or bottom" }
set stage_name "legalize-$active_tier"
set phase "legalize_$active_tier"
set stage_paths [handoff_stage_paths $stage_name]
handoff_bind_stage_io $stage_paths
handoff_log_paths $stage_paths
load_design $DEF_IN $SDC_IN "Legacy $stage_name"

pin3d_with_tier_view $active_tier {
  set input_locks [pin3d_capture_placement_locks]
  log_cmd apply_tier_policy $active_tier -fixlib 1 -allow_net [pin3d_resolve_allow_net $active_tier]
  pin3d_restore_placement_locks $input_locks
  if {[_pin3d_boolean_env PIN3D_LOCAL_TREE_ENABLE 1]} {
    source $::env(OPENROAD_SCRIPTS_DIR)/tier_local_tree.tcl
    set trees [log_cmd pin3d_build_local_trees_for_tier $active_tier \
      -report [file join $LOG_DIR "$phase.local_tree.rpt"]]
    if {[dict get $trees buffers] > 0} {
      log_cmd detailed_placement
    }
  }

  report_legacy_tier_diagnostics $phase before
  legacy_opt_lg_design $skip_timing $skip_ties
  pin3d_metrics_invalidate_cache
  report_legacy_tier_diagnostics $phase after
}

pin3d_clear_macro_halos
handoff_write_stage_outputs $stage_paths -copy_sdc 1 -write_image 1 -write_manifest 1
pin3d_with_tier_view $active_tier {
  report_metrics 3 "detailed place_$active_tier" true false
}
exit
