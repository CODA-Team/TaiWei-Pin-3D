# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-design-opt | Optimize, legalize and check upper, then bottom.
# Input  3_legalize.def/.v/.sdc from Innovus or OpenROAD
# Output 3_place.def/.v/.sdc for CTS
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tie_cells.tcl
source $::env(CADENCE_SCRIPTS_DIR)/place_common.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tier_cell_policy.tcl
source $::env(CADENCE_SCRIPTS_DIR)/cts_stage_common.tcl

# 1. Define the stage files.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set REPORTS_DIR [_get REPORTS_DIR]
set DEF_IN      [file join $RESULTS_DIR 3_legalize.def]
set V_IN        [file join $RESULTS_DIR 3_legalize.v]
set SDC_IN      [file join $RESULTS_DIR 3_legalize.sdc]
set DEF_OUT     [file join $RESULTS_DIR 3_place.def]
set V_OUT       [file join $RESULTS_DIR 3_place.v]
set SDC_OUT     [file join $RESULTS_DIR 3_place.sdc]

set images {}

# 2. Either tool can supply 3_legalize. The stage skip also disables tie repair.
set protect_inactive [cds_boolean PIN3D_INACTIVE_TIER_DONT_TOUCH 1]
set skip_repair [cds_skip SKIP_CDS_DESIGN_OPT_REPAIR]
set skip_design [cds_skip SKIP_CDS_DESIGN_OPT_REPAIR_DESIGN]
set run_design [expr {!$skip_repair && !$skip_design}]
set opt_args [cds_opt_args CDS_DESIGN_OPT_ARGS]
set receive_roots [cts_receive_roots]
set receive_tier [cts_receive_tier]

# 3. Load the legal placement once and set placement options.
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN
source $::env(CADENCE_SCRIPTS_DIR)/tier_metrics.tcl

if {$run_design && [dict size $receive_roots]} { cts_check_receive_clocks $receive_roots }
cds::log_cmd pmu::set_all_tier_macros_fixed
cds_apply_routing_layers
cds::log_cmd setPlaceMode -place_detail_legalization_inst_gap 1 {*}[cds_args CDS_PLACE_MODE_ARGS]
cds::log_cmd setFillerMode -fitGap true

# 4. Optimize each die. Skipping repair still requires legal placement.
foreach tier {upper bottom} {
  set tag 3_design_opt_$tier
  set report [file join $REPORTS_DIR $tag.rpt]
  set allow_net [pin3d_resolve_allow_net $tier]

  pc::with_placement_tier $tier -fixlib 1 -notouch $protect_inactive -allow_net $allow_net {
    cds::log_cmd rebuild_rows_for_site $::env(PLACE_SITE) $tier
    pmu::reset_tier_halos $tier

    if {$run_design} {
      pc::select_footprints $tier
      cds::log_cmd optDesign -preCTS {*}$opt_args -outDir $REPORTS_DIR -prefix $tag
    }
    # Group direct clock sinks while the receive rows are active and the
    # clock is still unrouted. CCOpt will lock clock wires in the next stage.
    if {$run_design && $tier eq $receive_tier} {
      set index 0
      dict for {net master} $receive_roots {
        cts_insert_receive_root $net $master $tier $index
        incr index
      }
    }
    if {!$skip_repair} { cds::log_cmd pc::repair_tie_cells $tag }
    cds::log_cmd cds::connect_missing_supplies

    # Legalize new buffers and ties while the opposite die is still fixed.
    if {!$skip_repair} { cds::log_cmd refinePlace }
    set legal [pc::check_placement $tier $report]
    pc::save_image images [file join $LOG_DIR $tag.png] $tier
  }
  if {!$legal} { error "Cannot publish 3_place. See $report" }
}

# 5. Report and export the full stack for CTS.
cds_stage_metrics [file join $LOG_DIR 3_design_opt.nets]
cds::log_cmd defOut -netlist -floorplan -unplaced $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
file copy -force $SDC_IN $SDC_OUT
pc::finish_stage design-opt cds-design-opt \
  [list $DEF_IN $V_IN $SDC_IN] [list $DEF_OUT $V_OUT $SDC_OUT] $images
exit
