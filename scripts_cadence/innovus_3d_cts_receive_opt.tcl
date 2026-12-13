# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-cts-receive-opt | Optimize the tier opposite CTS_LAYER.
# Input  4_0_cts_owner_tree.def/.v/.sdc
# Output 4_1_cts_receive_opt.def/.v/.sdc
# Make swaps the LEF views so the owner tier is COVER.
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
set DEF_IN      [file join $RESULTS_DIR 4_0_cts_owner_tree.def]
set V_IN        [file join $RESULTS_DIR 4_0_cts_owner_tree.v]
set SDC_IN      [file join $RESULTS_DIR 4_0_cts_owner_tree.sdc]
set DEF_OUT     [file join $RESULTS_DIR 4_1_cts_receive_opt.def]
set V_OUT       [file join $RESULTS_DIR 4_1_cts_receive_opt.v]
set SDC_OUT     [file join $RESULTS_DIR 4_1_cts_receive_opt.sdc]
set ENC_OUT     [file join $OBJECTS_DIR ${DESIGN}_cts_receive_opt.enc]
set PNG_OUT     [file join $LOG_DIR 4_1_cts_receive_opt.png]

# 2. Keep the routed owner tree and optimize the receive tier independently.
set active_tier [cts_receive_tier]
set fixed_tier  [cts_owner_tier]
set report      [file join $REPORTS_DIR 4_cts_$active_tier.rpt]
set place_mode  [cds_args CDS_PLACE_MODE_ARGS]
set skip_repair [cds_skip SKIP_CDS_CTS_RECEIVE_REPAIR]
set opt_args [cds_opt_args CDS_CTS_RECEIVE_OPT_ARGS]

# 3. Import the full-stack DEF and netlist under this pass's LEF view.
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN
source $::env(CADENCE_SCRIPTS_DIR)/tier_metrics.tcl

cds_apply_routing_layers
cts_apply_common_ccopt_setup

# 4. Freeze the inactive tier and apply the active library, row and net policy.
set allow_net [pin3d_resolve_allow_net $active_tier]
puts "INFO(CDS): cts-receive-opt active=$active_tier inactive=$fixed_tier"
cds_stage_metrics [file join $LOG_DIR cts_receive_opt.before.nets] -clock_only 1
# Freeze owner geometry and keep both tiers visible to timing analysis.
pc::with_placement_tier $active_tier -fixlib 1 -notouch 0 -allow_net $allow_net {
  cds::log_cmd rebuild_rows_for_site $::env(PLACE_SITE) $active_tier
  pmu::reset_tier_halos $active_tier
  if {[llength $place_mode]} { cds::log_cmd setPlaceMode {*}$place_mode }

  # 5. Keep placement and supply checks active even when repair is skipped.
  if {!$skip_repair} {
    pc::select_footprints $active_tier
    cds::log_cmd optDesign -postCTS -outDir $REPORTS_DIR -prefix cts_receive_opt {*}$opt_args
  }
  cds::log_cmd cds::connect_missing_supplies
  if {![pc::check_placement $active_tier $report]} {
    error "Cannot publish CTS on $active_tier. See $report"
  }
  set PNG_OUT [cds_stage_image $PNG_OUT clock $active_tier]
}
cds_stage_metrics [file join $LOG_DIR cts_receive_opt.after.nets] -clock_only 1

# 6. Export routed clocks and the updated netlist for the next process.
cds::log_cmd defOut -floorplan -routing $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
file copy -force $SDC_IN $SDC_OUT
cds::log_cmd saveDesign $ENC_OUT
cds::require_outputs [list $DEF_OUT $V_OUT $SDC_OUT]
cds_write_stage_manifest $RESULTS_DIR cts-receive-opt cds-cts-receive-opt [dict create \
  def_in $DEF_IN v_in $V_IN sdc_in $SDC_IN def_out $DEF_OUT v_out $V_OUT \
  sdc_out $SDC_OUT enc_out $ENC_OUT png_out $PNG_OUT owner_tier $fixed_tier receive_tier $active_tier]
puts "CDS_CTS_COMPLETE 4_1_cts_receive_opt"
exit
