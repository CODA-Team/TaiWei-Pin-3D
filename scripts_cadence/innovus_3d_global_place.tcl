# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-global-place-rounds | Optimize upper then bottom for each round in one database.
# Input  3_place_init.def/.v/.sdc
# Output 3_legalize.def/.v/.sdc for either DesignOpt implementation.
# Innovus places and legalizes together. Check the final pass on each tier.
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tie_cells.tcl
source $::env(CADENCE_SCRIPTS_DIR)/place_common.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tier_cell_policy.tcl

# 1. Define the stage files.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set REPORTS_DIR [_get REPORTS_DIR]
set DEF_IN      [file join $RESULTS_DIR 3_place_init.def]
set V_IN        [file join $RESULTS_DIR 3_place_init.v]
set SDC_IN      [file join $RESULTS_DIR 3_place_init.sdc]
set DEF_OUT     [file join $RESULTS_DIR 3_legalize.def]
set V_OUT       [file join $RESULTS_DIR 3_legalize.v]
set SDC_OUT     [file join $RESULTS_DIR 3_legalize.sdc]

set images {}

# 2. Select placement options. Zero rounds only verify and forward Init.
set rounds [_get OUTER_ITERATIONS 1]
if {![regexp {^[0-9]+$} $rounds]} { error "OUTER_ITERATIONS must be a non-negative integer" }
scan $rounds %d rounds
set inputs [list $DEF_IN $V_IN $SDC_IN]
set outputs [list $DEF_OUT $V_OUT $SDC_OUT]
set init_manifest [file join $RESULTS_DIR handoffs place-init.tcl]
set protect_inactive [cds_boolean PIN3D_INACTIVE_TIER_DONT_TOUCH 1]
set skip_repair [cds_skip SKIP_CDS_GLOBAL_PLACE_REPAIR]
set opt_args [cds_args CDS_GLOBAL_PLACE_ARGS]
set place_args [cds_args CDS_GLOBAL_PLACE_NO_REPAIR_ARGS]
set full_gp [expr {"-incremental" ni $opt_args && "-incremental_timing" ni $opt_args}]

# 3. Skip the database load only for a verified zero-round restart.
set reuse_init [expr {$rounds == 0 && [pc::init_checked $init_manifest $inputs]}]
if {!$reuse_init} {
  set sdc $SDC_IN
  source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
  cds_load_design $V_IN $SDC_IN $DEF_IN
  source $::env(CADENCE_SCRIPTS_DIR)/tier_metrics.tcl

  cds::log_cmd pmu::set_all_tier_macros_fixed
  cds_apply_routing_layers
  cds::log_cmd setPlaceMode -place_detail_legalization_inst_gap 1 {*}[cds_args CDS_PLACE_MODE_ARGS]
  cds::log_cmd setFillerMode -fitGap true
}
if {$rounds == 0} {
  if {$reuse_init} {
    puts "INFO(CDS): Reusing both verified Init passes"
  } else {
    pc::check_initial_placement $REPORTS_DIR
  }
  foreach src $inputs dst $outputs { file copy -force $src $dst }
  pc::finish_stage global-place cds-global-place-rounds $inputs $outputs $images
  exit
}

# 4. Each round optimizes upper then bottom, sharing one database.
for {set round 1} {$round <= $rounds} {incr round} {
  foreach tier {upper bottom} {
    set tag "3_global_place_${round}_$tier"
    puts "INFO(CDS): Global placement round=$round/$rounds active=$tier"
    set report [file join $REPORTS_DIR $tag.rpt]
    set allow_net [pin3d_resolve_allow_net $tier]

    pc::with_placement_tier $tier -fixlib 1 -notouch $protect_inactive -allow_net $allow_net {
      cds::log_cmd rebuild_rows_for_site $::env(PLACE_SITE) $tier
      pmu::reset_tier_halos $tier

      if {$skip_repair} {
        cds::log_cmd place_design -incremental -noPrePlaceOpt {*}$place_args
      } else {
        pc::select_footprints $tier
        # Innovus can silently skip GP after the first call in one session.
        if {$full_gp} { cds::log_cmd setPlaceMode -place_opt_run_global_place full }
        cds::log_cmd place_opt_design -out_dir $REPORTS_DIR -prefix $tag {*}$opt_args
        cds::log_cmd pc::repair_tie_cells $tag
      }
      cds::log_cmd cds::connect_missing_supplies
      set legal [pc::check_placement $tier $report]
      # Timing optimization can leave an inserted buffer overlapping a cell.
      # Retry once, in the same tier view, only if the final pass needs it.
      if {!$legal && !$skip_repair && $round == $rounds} {
        puts "INFO(CDS): Rechecking $tier after local placement repair. First report: $report"
        cds::log_cmd refinePlace
        set report [file join $REPORTS_DIR ${tag}_refined.rpt]
        set legal [pc::check_placement $tier $report]
      }
      pc::save_image images [file join $LOG_DIR $tag.png] $tier
    }
    if {$round == $rounds && !$legal} { error "Cannot publish 3_legalize. See $report" }
  }
}

# 5. Publish one legalized checkpoint for either DesignOpt implementation.
cds_stage_metrics [file join $LOG_DIR 3_global_place.nets]
cds::log_cmd defOut -netlist -floorplan -unplaced $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
file copy -force $SDC_IN $SDC_OUT
pc::finish_stage global-place cds-global-place-rounds $inputs $outputs $images
exit
