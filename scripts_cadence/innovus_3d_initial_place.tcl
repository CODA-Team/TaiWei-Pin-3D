# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-place-init | Initialize bottom, upper, then bottom in one database.
# place_design can remove buffers and change connectivity during initialization.
# Input  2_floorplan.def/.v/.sdc
# Output 3_place_init.def/.v/.sdc
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tie_cells.tcl
source $::env(CADENCE_SCRIPTS_DIR)/place_common.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tier_cell_policy.tcl

# 1. Define the stage files.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set REPORTS_DIR [_get REPORTS_DIR]
set DEF_IN      [file join $RESULTS_DIR 2_floorplan.def]
set V_IN        [file join $RESULTS_DIR 2_floorplan.v]
set SDC_IN      [file join $RESULTS_DIR 2_floorplan.sdc]
set DEF_OUT     [file join $RESULTS_DIR 3_place_init.def]
set V_OUT       [file join $RESULTS_DIR 3_place_init.v]
set SDC_OUT     [file join $RESULTS_DIR 3_place_init.sdc]

set images {}

# 2. Skip pre-place optimization and tie repair together when requested.
set protect_inactive [cds_boolean PIN3D_INACTIVE_TIER_DONT_TOUCH 1]
set skip_repair [cds_skip SKIP_CDS_INITIAL_PLACE_REPAIR]
set place_args [cds_args CDS_INITIAL_PLACE_ARGS]
if {$skip_repair && "-noPrePlaceOpt" ni $place_args} {
  lappend place_args -noPrePlaceOpt
}

# 3. Load the floorplan once and set placement options.
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN
source $::env(CADENCE_SCRIPTS_DIR)/tier_metrics.tcl

cds::log_cmd pmu::set_all_tier_macros_fixed
cds_apply_routing_layers
cds::log_cmd setPlaceMode -place_detail_legalization_inst_gap 1 {*}[cds_args CDS_PLACE_MODE_ARGS]
cds::log_cmd setFillerMode -fitGap true

# 4. Bootstrap bottom, place upper, then revisit bottom using upper locations.
# Only the last check of each tier describes the final placement.
set pass 0
foreach tier {bottom upper bottom} {
  incr pass
  set tag "3_place_init_${pass}_$tier"
  puts "INFO(CDS): Initial placement pass=$pass active=$tier"
  set report [file join $REPORTS_DIR $tag.rpt]
  set allow_net [pin3d_resolve_allow_net $tier]

  pc::with_placement_tier $tier -fixlib 1 -notouch $protect_inactive -allow_net $allow_net {
    cds::log_cmd rebuild_rows_for_site $::env(PLACE_SITE) $tier
    pmu::reset_tier_halos $tier

    cds::log_cmd place_design {*}$place_args
    if {!$skip_repair} { cds::log_cmd pc::repair_tie_cells $tag }
    cds::log_cmd cds::connect_missing_supplies
    set legal [pc::check_placement $tier $report]
    pc::save_image images [file join $LOG_DIR $tag.png] $tier
  }
  set last_check($tier) $legal
}

# 5. Keep the updated netlist. GP can still improve an imperfect Init.
cds_stage_metrics [file join $LOG_DIR 3_place_init.nets]
cds::log_cmd defOut -netlist -floorplan -unplaced $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
file copy -force $SDC_IN $SDC_OUT
set legal_inputs {}
if {$last_check(upper) && $last_check(bottom)} {
  set legal_inputs [pc::init_check_key [list $DEF_OUT $V_OUT $SDC_OUT]]
}
pc::finish_stage place-init cds-place-init \
  [list $DEF_IN $V_IN $SDC_IN] [list $DEF_OUT $V_OUT $SDC_OUT] $images \
  [dict create legal_inputs $legal_inputs]
exit
