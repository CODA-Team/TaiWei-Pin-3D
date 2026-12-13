# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-postroute-receive / cds-postroute-owner | Optimize one active tier.
# Input  5_0_route.{def,v,sdc} (receive) or 5_1_postroute_receive.* (owner)
# Output 5_1_postroute_receive.* (receive) or 5_route.* (owner) and per-die ENC
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/cts_stage_common.tcl
source $::env(CADENCE_SCRIPTS_DIR)/route_options.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tier_cell_policy.tcl
source $::env(CADENCE_SCRIPTS_DIR)/place_common.tcl

# 1. The receiver runs first. The owner uses its updated routed netlist.
set RESULTS_DIR [_get RESULTS_DIR]
set OBJECTS_DIR [_get OBJECTS_DIR]
set REPORTS_DIR [_get REPORTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set role        [_get CDS_POSTROUTE_ROLE]
if {$role eq "receive"} {
  set input_stem    5_0_route
  set output_stem   5_1_postroute_receive
  set active_tier   [cts_receive_tier]
  set fixed_tier    [cts_owner_tier]
  set report_prefix $output_stem
  set ENC_OUT       [file join $OBJECTS_DIR ${DESIGN}_postroute_receive.enc]
} elseif {$role eq "owner"} {
  set input_stem    5_1_postroute_receive
  set output_stem   5_route
  set active_tier   [cts_owner_tier]
  set fixed_tier    [cts_receive_tier]
  set report_prefix 5_2_postroute_owner
  set ENC_OUT       [file join $OBJECTS_DIR ${DESIGN}_postroute_owner.enc]
} else {
  error "CDS_POSTROUTE_ROLE must be receive or owner"
}
set DEF_IN  [file join $RESULTS_DIR $input_stem.def]
set V_IN    [file join $RESULTS_DIR $input_stem.v]
set SDC_IN  [file join $RESULTS_DIR $input_stem.sdc]
set DEF_OUT [file join $RESULTS_DIR $output_stem.def]
set V_OUT   [file join $RESULTS_DIR $output_stem.v]
set SDC_OUT [file join $RESULTS_DIR $output_stem.sdc]
set PNG_OUT [file join $LOG_DIR $report_prefix.png]

# 2. Import the text checkpoint so this process uses the Make target's COVER
# view. Restoring the route-only ENC would reload its saved library view.
set iterations  [_get DETAILED_ROUTE_END_ITERATION 20]
set skip_repair [cds_skip SKIP_CDS_POSTROUTE_REPAIR]
set protect_inactive [cds_boolean PIN3D_INACTIVE_TIER_DONT_TOUCH 1]
set opt_args [cds_opt_args CDS_POSTROUTE_OPT_ARGS]
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN
source $::env(CADENCE_SCRIPTS_DIR)/tier_metrics.tcl

cds_apply_routing_layers
route_apply_router_setup $iterations
route_propagate_clocks
cts_apply_common_ccopt_setup

# 3. Fix the inactive tier during each ECO. A skipped pass
# still reconnects missing supplies and forwards its text checkpoint.
puts "INFO(CDS): Post-route role=$role active=$active_tier inactive=$fixed_tier"
route_report_nets $LOG_DIR $report_prefix before
if {!$skip_repair} {
  set allow_net [pin3d_resolve_allow_net $active_tier]
  pc::with_placement_tier $active_tier -fixlib 1 -notouch $protect_inactive -allow_net $allow_net {
    # The routed DEF anchors existing cells and power rails to this row origin.
    # Only build rows when the input lacks a single grid for the active site.
    set sites [dbGet -e -u top.fPlan.rows.site.name]
    if {$sites ne [list $::env(PLACE_SITE)]} {
      cds::log_cmd rebuild_rows_for_site $::env(PLACE_SITE) $active_tier
    } else {
      puts "INFO(CDS): Keeping routed DEF rows on $::env(PLACE_SITE)"
    }
    pmu::reset_tier_halos $active_tier
    pc::select_footprints $active_tier
    cds::log_cmd optDesign -postRoute -outDir $REPORTS_DIR \
      -prefix postroute_$role {*}$opt_args
    set report [file join $REPORTS_DIR $report_prefix.place.rpt]
    if {![pc::check_placement $active_tier $report]} {
      error "Cannot publish postRoute ECO on $active_tier. See $report"
    }
    set PNG_OUT [cds_stage_image $PNG_OUT postroute $active_tier]
  }
} else {
  set PNG_OUT ""
}
cds::log_cmd cds::connect_missing_supplies
route_report_nets $LOG_DIR $report_prefix after

# 4. The ENC retains the inactive COVER masters. The next pass imports
# DEF, Verilog and SDC with its own LEF view.
cds::log_cmd defOut -netlist -floorplan -routing $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
file copy -force -- $SDC_IN $SDC_OUT
cds::require_outputs [list $DEF_OUT $V_OUT $SDC_OUT]
cds::log_cmd saveDesign $ENC_OUT
cds_write_stage_manifest $RESULTS_DIR postroute-$role cds-postroute-$role [dict create \
  def_in $DEF_IN v_in $V_IN sdc_in $SDC_IN def_out $DEF_OUT v_out $V_OUT \
  sdc_out $SDC_OUT enc_out $ENC_OUT png_out $PNG_OUT tier $active_tier]
puts "CDS_ROUTE_COMPLETE $report_prefix"
exit
