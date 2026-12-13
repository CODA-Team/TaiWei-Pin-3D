# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-cts-owner-tree | Build the clock tree on CTS_LAYER.
# Input  3_place.def/.v/.sdc
# Output 4_0_cts_owner_tree.def/.v/.sdc
# The receive tier stays COVER for both CCOpt and owner postCTS optimization.
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/cts_stage_common.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tier_cell_policy.tcl
source $::env(CADENCE_SCRIPTS_DIR)/place_common.tcl

# 1. Select the input and output checkpoints.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set REPORTS_DIR [_get REPORTS_DIR]
set OBJECTS_DIR [_get OBJECTS_DIR]
set DEF_IN      [file join $RESULTS_DIR 3_place.def]
set V_IN        [file join $RESULTS_DIR 3_place.v]
set SDC_IN      [file join $RESULTS_DIR 3_place.sdc]
set DEF_OUT     [file join $RESULTS_DIR 4_0_cts_owner_tree.def]
set V_OUT       [file join $RESULTS_DIR 4_0_cts_owner_tree.v]
set SDC_OUT     [file join $RESULTS_DIR 4_0_cts_owner_tree.sdc]
set ENC_OUT     [file join $OBJECTS_DIR ${DESIGN}_cts_owner_tree.enc]
set PNG_OUT     [file join $LOG_DIR 4_0_cts_owner_tree.png]
set WRAPPER_V   [file join $RESULTS_DIR 4_0_cts_owner_tree.wrapper.v]
set WRAPPER_SDC [file join $RESULTS_DIR 4_0_cts_owner_tree.wrapper.sdc]
set HANDOFF_OUT [file join $RESULTS_DIR 4_0_cts_handoff.manifest]

# 2. Run both optimizations by default. Standalone CTS skips both.
set active_tier [cts_owner_tier]
set fixed_tier  [cts_receive_tier]
set spec_args   [cds_args CDS_CTS_SPEC_ARGS]
set cts_args    [cds_args CDS_CTS_ARGS]
set report      [file join $REPORTS_DIR 4_cts_$active_tier.rpt]
set place_mode  [cds_args CDS_PLACE_MODE_ARGS]
set skip_repair [cds_skip SKIP_CDS_CTS_OWNER_REPAIR]
if {$skip_repair && "-cts" ni $cts_args} { lappend cts_args -cts }
set opt_args [cds_opt_args CDS_CTS_OWNER_OPT_ARGS]
set skip_postcts [cds_skip SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS]

# 3. Import the full-stack DEF and netlist under this pass's LEF view.
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN
source $::env(CADENCE_SCRIPTS_DIR)/tier_metrics.tcl

cds_apply_routing_layers
cts_apply_common_ccopt_setup

# Keep the pre-CTS reference and clock-domain metadata for diagnostics.
file copy -force $V_IN $WRAPPER_V
file copy -force $SDC_IN $WRAPPER_SDC
cts_write_handoff_manifest $HANDOFF_OUT owner-tree

# 4. Freeze the inactive tier and apply the active library, row and net policy.
set allow_net [pin3d_resolve_allow_net $active_tier]
puts "INFO(CDS): cts-owner-tree active=$active_tier inactive=$fixed_tier"
cds_stage_metrics [file join $LOG_DIR cts_owner_tree.before.nets] -clock_only 1
# Clock construction must reach pins on the other die. Freeze its geometry
# while leaving its logical cells available for clock reconnection.
pc::with_placement_tier $active_tier -fixlib 1 -notouch 0 -allow_net $allow_net {
  cds::log_cmd rebuild_rows_for_site $::env(PLACE_SITE) $active_tier
  pmu::reset_tier_halos $active_tier
  if {[llength $place_mode]} { cds::log_cmd setPlaceMode {*}$place_mode }
  pc::select_footprints $active_tier

  # 5. Synthesize clocks, connect new cells and check placement.
  cds::log_cmd create_ccopt_clock_tree_spec {*}$spec_args
  cds::log_cmd ccopt_design {*}$cts_args

  # Optimize on the owner rows before the next process switches the LEF views.
  if {"-cts" ni $cts_args && !$skip_postcts} {
    cds::log_cmd optDesign -postCTS -outDir $REPORTS_DIR -prefix cts_owner_opt {*}$opt_args
  }
  cds::log_cmd cds::connect_missing_supplies
  if {![pc::check_placement $active_tier $report]} {
    error "Cannot publish CTS on $active_tier. See $report"
  }
  set PNG_OUT [cds_stage_image $PNG_OUT clock $active_tier]
}
cds_stage_metrics [file join $LOG_DIR cts_owner_tree.after.nets] -clock_only 1

# 6. Export routed clocks and the updated netlist for the next process.
cds::log_cmd defOut -floorplan -routing $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
file copy -force $SDC_IN $SDC_OUT
cds::log_cmd saveDesign $ENC_OUT
cds::require_outputs [list $DEF_OUT $V_OUT $SDC_OUT]
cds_write_stage_manifest $RESULTS_DIR cts-owner-tree cds-cts-owner-tree [dict create \
  def_in $DEF_IN v_in $V_IN sdc_in $SDC_IN def_out $DEF_OUT v_out $V_OUT \
  sdc_out $SDC_OUT enc_out $ENC_OUT png_out $PNG_OUT \
  wrapper_v $WRAPPER_V wrapper_sdc $WRAPPER_SDC owner_tier $active_tier receive_tier $fixed_tier]
puts "CDS_CTS_COMPLETE 4_0_cts_owner_tree"
exit
