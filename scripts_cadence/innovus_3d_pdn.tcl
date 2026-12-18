# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-3d-pdn-only | Build both power grids in one Innovus database.
# Input  2_5_place_macro_bottom.def/.v, 1_synth.sdc
# Output 2_floorplan.def/.v/.sdc and an image after each tier
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tier_cell_policy.tcl

# 1. A normal run reads the macro checkpoint and publishes the final grid.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set DEF_IN      [file join $RESULTS_DIR 2_5_place_macro_bottom.def]
set V_IN        [file join $RESULTS_DIR 2_5_place_macro_bottom.v]
set SDC_IN      [file join $RESULTS_DIR 1_synth.sdc]
set DEF_OUT     [file join $RESULTS_DIR 2_floorplan.def]
set V_OUT       [file join $RESULTS_DIR 2_floorplan.v]
set SDC_OUT     [file join $RESULTS_DIR 2_floorplan.sdc]

# 2. Check both platform recipes before loading the design.
foreach tier {bottom upper} {
  set key [string toupper $tier]
  set site($tier) [_get ${key}_SITE [_get PLACE_SITE]]
  set recipe($tier) [_get CDS_PDN_${key}_TCL [file join $::env(PLATFORM_DIR) util pdn_config_${tier}.tcl]]
  cds_require_files $recipe($tier)
}

set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN

# 3. Keep both grids in memory. Hide the inactive masters and park their
# fixed macros while cutRow runs. Restore placement even if a recipe fails.
set images {}
foreach tier {bottom upper} {
  set inactive [expr {$tier eq "bottom" ? "upper" : "bottom"}]
  set saved_view [cds_hide_pdn_tier $inactive]
  try {
    set rows [cds::log_cmd rebuild_rows_for_site $site($tier) $tier]
    pmu::reset_tier_halos $tier

    # addStripe stops at the current core boundary. A finer site can have
    # rails beyond that boundary. Fit the mesh to its rows for this pass.
    set saved_core [lindex [dbGet -d top.fPlan.coreBox] 0]
    set dbu [dbGet head.dbUnits]
    set tier_core [lmap value $rows {expr {round($value * $dbu)}}]
    set change_core [expr {$site(upper) ne $site(bottom) && $saved_core ne $tier_core}]
    try {
      if {$change_core} { cds::log_cmd dbSetFPlanCoreBox [dbGet top.fPlan] {*}$tier_core }
      cds::log_cmd source $recipe($tier)
    } finally {
      if {$change_core} { cds::log_cmd dbSetFPlanCoreBox [dbGet top.fPlan] {*}$saved_core }
    }

    puts "INFO(CDS): PDN complete tier=$tier rows=[llength [dbGet -e top.fPlan.rows]]"
    # Innovus 21.39 dumpToGIF can move and rotate unplaced instances.
    # Row cutting is done. Re-pin parked macros before drawing, keeping
    # the COVER view for the snapshot and the geometry checks in finally.
    foreach inst [dict keys [dict get $saved_view macros]] { dbSet $inst.pStatus fixed }
    set image [cds_stage_image [file join $LOG_DIR 2_6_floorplan_pdn_${tier}.png] pdn $tier]
    if {$image ne ""} { lappend images $image }
  } finally {
    cds_restore_pdn_tier $saved_view
  }

  # Keep the lower wires. Start the upper recipe with fresh stripe/via rules.
  if {$tier eq "bottom"} {
    cds::log_cmd setAddStripeMode -reset
    cds::log_cmd setViaGenMode -reset
    cds::log_cmd setGenerateViaMode -auto [expr {[cds_boolean CDS_GENERATE_VIAS 1] ? "true" : "false"}]
  }
}

# 4. Only the completed full stack is a placement input.
cds::log_cmd defOut -netlist -floorplan -unplaced $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
file copy -force $SDC_IN $SDC_OUT
cds::require_outputs [list $DEF_OUT $V_OUT $SDC_OUT]
cds_write_stage_manifest $RESULTS_DIR pdn cds-3d-pdn-only [dict create \
  def_in $DEF_IN v_in $V_IN sdc_in $SDC_IN def_out $DEF_OUT v_out $V_OUT \
  sdc_out $SDC_OUT png_out [lindex $images end] images $images]
exit
