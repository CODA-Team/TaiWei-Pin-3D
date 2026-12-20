# ============================================================
# legalize_3d.tcl
# Legalize each die in the same full-stack OpenROAD database.
# Input:  3_global_place.{def,v,sdc} or a current native ODB with its SDC.
# Output: 3_legalize.{odb,def,v,sdc}. DEF and Verilog also support Innovus.
# Upper then bottom. LEGALIZE_ARGS appends DPL options. The displacement
# budget uses PIN3D_DPL_MAX_DISPLACEMENT_<TIER> then the shared fallback.
# ============================================================

# 1. Load utilities
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/detailed_placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl

# 2. Define stage files
set RESULTS_DIR [_get RESULTS_DIR]
set IMAGES_DIR  [file join [_get REPORTS_DIR] images]
set stage_name  legalize
set ODB_IN      [file join $RESULTS_DIR 3_global_place.odb]
set DEF_IN      [file join $RESULTS_DIR 3_global_place.def]
set SDC_IN      [file join $RESULTS_DIR 3_global_place.sdc]
set ODB_OUT     [file join $RESULTS_DIR 3_legalize.odb]
set DEF_OUT     [file join $RESULTS_DIR 3_legalize.def]
set V_OUT       [file join $RESULTS_DIR 3_legalize.v]
set SDC_OUT     [file join $RESULTS_DIR 3_legalize.sdc]

set legalize_args [get_env_args LEGALIZE_ARGS]
set padding [_get CELL_PAD_IN_SITES_DETAIL_PLACEMENT]

# 3. Retain native state when available. A portable import starts in a
# fresh variant with a connected DEF and no tool-specific database.
set design_in $ODB_IN
if {![file isfile $ODB_IN] || [file exists $ODB_IN.stale]} {
  set design_in $DEF_IN
}
load_design $design_in $SDC_IN "Starting 3D legalization"
utl::set_metrics_stage "place__legalize__{}"
report_placement_metrics legalize before

# 4. Legalize and check each die.
# The inactive masters are temporarily COVER during 2D DPL. Rebuild the
# active site's rows, use its displacement budget, and restore the full
# physical view before switching dies.
foreach tier {upper bottom} {
  # Placement changes geometry only, so leave net and cell locks untouched.
  pin3d_with_tier_view $tier {
    log_cmd apply_tier_policy $tier -netlist_mask 0 -rebuild_rows 1
    log_cmd set_placement_padding -global -left $padding -right $padding
    set limits [_get PIN3D_DPL_MAX_DISPLACEMENT_[string toupper $tier]]
    log_cmd detailed_placement {*}[pin3d_detailed_placement_args $limits] {*}$legalize_args
    log_cmd check_placement -verbose
    # Capture this die while its legal rows and physical view are active.
    pin3d_save_stage_image [file join $IMAGES_DIR "3_legalize_${tier}.webp"] legalization $tier
  }
  pin3d_metrics_invalidate_cache
}

# 5. Publish the legal full-stack checkpoint.
report_placement_metrics legalize after
pin3d_clear_macro_halos
log_cmd write_db $ODB_OUT
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
file delete -- $ODB_OUT.stale

# Preserve original SDC/Tcl constraints; legalization does not edit them.
file copy -force $SDC_IN $SDC_OUT

pin3d_record_stage $design_in placement_estimate

exit
