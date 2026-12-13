# ============================================================
# design_opt_3d.tcl
# Improve, repair and re-legalize each die before clock synthesis.
# Input:  3_legalize.odb (native) or 3_legalize.def (exchange), plus 3_legalize.sdc.
# Output: 3_place.odb, 3_place.def, 3_place.v, 3_place.sdc.
# Upper then bottom. DESIGN_OPT_IMPROVE_ARGS, REPAIR_DESIGN_ARGS and
# DESIGN_OPT_DPL_ARGS append options to their respective commands.
# SKIP_DESIGN_OPT_REPAIR=1 skips repair_design and repair_tie_fanout on both
# dies. PIN3D_LOCAL_TREE_ENABLE independently controls local buffer trees.
# ============================================================

# 1. Load utilities
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/detailed_placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_opt_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/pdn_macro_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl

# 2. Define stage files and options
set RESULTS_DIR [_get RESULTS_DIR]
set REPORTS_DIR [_get REPORTS_DIR]
set IMAGES_DIR  [file join $REPORTS_DIR images]
set stage_name  design_opt
set ODB_IN      [file join $RESULTS_DIR 3_legalize.odb]
set DEF_IN      [file join $RESULTS_DIR 3_legalize.def]
set SDC_IN      [file join $RESULTS_DIR 3_legalize.sdc]
set ODB_OUT     [file join $RESULTS_DIR 3_place.odb]
set DEF_OUT     [file join $RESULTS_DIR 3_place.def]
set V_OUT       [file join $RESULTS_DIR 3_place.v]
set SDC_OUT     [file join $RESULTS_DIR 3_place.sdc]

set improve_args [get_env_args DESIGN_OPT_IMPROVE_ARGS]
set dpl_extra_args [get_env_args DESIGN_OPT_DPL_ARGS]
set padding [_get CELL_PAD_IN_SITES_DETAIL_PLACEMENT]
set enable_local_tree [_pin3d_boolean_env PIN3D_LOCAL_TREE_ENABLE 1]
if {$enable_local_tree} { source $::env(OPENROAD_SCRIPTS_DIR)/tier_local_tree.tcl }
set tie_separation 5
set skip_repair [stage_skip_repair SKIP_DESIGN_OPT_REPAIR]
set skip_design [repair_step_skipped SKIP_DESIGN_OPT_REPAIR_DESIGN $skip_repair]
set skip_ties [repair_step_skipped SKIP_DESIGN_OPT_REPAIR_TIE_FANOUT $skip_repair]
if {!$skip_design} {
  set design_repair_args [concat [repair_design_args] [get_env_args REPAIR_DESIGN_ARGS]]
}

# 3. Load the legalized checkpoint and preserve input protections.
# Native restarts retain the database. Imported checkpoints have only a
# connected DEF. Never substitute an older ODB from a different producer.
set design_in $ODB_IN
if {![file isfile $ODB_IN] || [file exists $ODB_IN.stale]} {
  set design_in $DEF_IN
}
load_design $design_in $SDC_IN "Starting 3D design optimization"
set input_locks [pin3d_capture_placement_locks]
utl::set_metrics_stage "place__design_opt__{}"
report_placement_metrics design_opt before

# 4. Optimize and re-legalize one die at a time.
# Keep both dies in the database while the active tier's placement view,
# libraries and optimization masks are selected.
foreach tier {upper bottom} {
  set tag 3_design_opt_$tier
  set allow_net [pin3d_resolve_allow_net $tier]
  pin3d_with_tier_view $tier {
    log_cmd apply_tier_policy $tier -fixlib 1 -allow_net $allow_net -rebuild_rows 1
    pin3d_restore_placement_locks $input_locks
    log_cmd set_placement_padding -global -left $padding -right $padding

    # 4a. Improve an already legal placement.
    log_cmd improve_placement {*}$improve_args
    log_cmd optimize_mirroring

    # 4b. Build high-fanout input trees on this tier, independently of electrical repair.
    if {$enable_local_tree} {
      log_cmd pin3d_build_local_trees_for_tier $tier -report [file join $REPORTS_DIR $tag.local_tree.rpt]
      pin3d_connect_existing_stdcell_pg
    }
    log_cmd estimate_parasitics -placement

    # 4c. Electrical design-rule repair (not setup/hold timing repair).
    if {!$skip_design} {
      log_cmd repair_design {*}$design_repair_args
    } else {
      puts "INFO(OR): repair_design disabled"
    }

    # 4d. Replicate the active tier's tie cells using the existing 5 um separation.
    if {!$skip_ties} {
      foreach spec [list $::env(TIELO_CELL_AND_PORT) $::env(TIEHI_CELL_AND_PORT)] {
        log_cmd repair_tie_fanout -separation $tie_separation [pin3d_tie_lib_pin $spec]
      }
    } else {
      puts "INFO(OR): repair_tie_fanout disabled"
    }

    # 4e. Reconnect PG, then legalize and check the resulting placement once.
    pin3d_connect_existing_stdcell_pg
    set limits [_get PIN3D_DPL_MAX_DISPLACEMENT_[string toupper $tier]]
    log_cmd detailed_placement {*}[pin3d_detailed_placement_args $limits] {*}$dpl_extra_args
    log_cmd check_placement -verbose
  }
  pin3d_metrics_invalidate_cache
  pin3d_save_tier_image [file join $IMAGES_DIR $tag.webp] design_opt $tier
}

# 5. Publish the optimized full-stack placement for CTS.
pin3d_restore_placement_locks $input_locks -release_tier_locks
report_placement_metrics design_opt after
pin3d_clear_macro_halos
log_cmd write_db $ODB_OUT

# Carry the original SDC (including OpenROAD Tcl commands) unchanged.
file copy -force $SDC_IN $SDC_OUT
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT

exit
