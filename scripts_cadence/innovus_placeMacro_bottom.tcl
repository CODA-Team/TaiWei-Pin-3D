# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-place-macro-bottom | Place and fix bottom macros.
# Input  2_5_place_macro_upper.def/.v, 1_synth.sdc
# Output 2_5_place_macro_bottom.def/.v
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tier_cell_policy.tcl

# 1. Make selects the upper COVER view for this bottom pass.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set DEF_IN      [file join $RESULTS_DIR 2_5_place_macro_upper.def]
set V_IN        [file join $RESULTS_DIR 2_5_place_macro_upper.v]
set SDC_IN      [file join $RESULTS_DIR 1_synth.sdc]
set DEF_OUT     [file join $RESULTS_DIR 2_5_place_macro_bottom.def]
set V_OUT       [file join $RESULTS_DIR 2_5_place_macro_bottom.v]
set PNG_OUT     [file join $LOG_DIR 2_5_place_macro_bottom.png]
set macro_args  [cds_args CDS_MACRO_PLACE_ARGS]

set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN

# 2. Rebuild the active site grid and reset halos before concurrent placement.
# MACRO_PLACE_HALO_BOTTOM falls back to MACRO_PLACE_HALO.
cds::log_cmd apply_tier_policy bottom -fixlib 1
cds::log_cmd rebuild_rows_for_site $::env(PLACE_SITE) bottom
lassign [pmu::reset_tier_halos bottom] halo_x halo_y
if {[llength [pmu::get_tier_macro_insts bottom]]} {
  # Keep the original all-macro halo for the concurrent placement pass.
  cds::log_cmd addHaloToBlock -allMacro $halo_x $halo_y $halo_x $halo_y
  cds::log_cmd place_design -concurrent_macros {*}$macro_args
  cds::log_cmd refine_macro_place
  cds::log_cmd pmu::set_tier_macro_status bottom fixed
  cds::log_cmd pmu::snap_placed_to_mfg_grid
} else {
  puts "INFO(CDS): No bottom macros to place"
}

# 3. Publish a full-stack checkpoint even when this tier has no macros.
cds::log_cmd defOut -floorplan $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
cds::require_outputs [list $DEF_OUT $V_OUT]
set PNG_OUT [cds_stage_image $PNG_OUT macro bottom]
cds_write_stage_manifest $RESULTS_DIR macro-bottom cds-place-macro-bottom [dict create \
  def_in $DEF_IN v_in $V_IN sdc_in $SDC_IN def_out $DEF_OUT v_out $V_OUT png_out $PNG_OUT]
exit
