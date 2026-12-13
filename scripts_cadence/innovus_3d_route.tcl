# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-route | Route the merged stack in a single Innovus pass.
# Input  4_cts.{def,v,sdc}
# Output 5_route.{def,v,sdc}, <design>_postRoute.enc
#        cds-route-only writes 5_0_route.{def,v,sdc}, <design>_route_only.enc
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/cts_stage_common.tcl
source $::env(CADENCE_SCRIPTS_DIR)/route_options.tcl

# 1. Select the public route checkpoint or the input to staged ECO.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set OBJECTS_DIR [_get OBJECTS_DIR]
set DEF_IN      [file join $RESULTS_DIR 4_cts.def]
set V_IN        [file join $RESULTS_DIR 4_cts.v]
set SDC_IN      [file join $RESULTS_DIR 4_cts.sdc]
set output_mode [_get CDS_ROUTE_OUTPUT final]
if {$output_mode eq "final"} {
  set stage   route-legacy
  set target  cds-route
  set stem    5_route
  set ENC_OUT [file join $OBJECTS_DIR ${DESIGN}_postRoute.enc]
} elseif {$output_mode eq "staged"} {
  set stage   route-only
  set target  cds-route-only
  set stem    5_0_route
  set ENC_OUT [file join $OBJECTS_DIR ${DESIGN}_route_only.enc]
} else {
  error "Expected CDS_ROUTE_OUTPUT=final or staged"
}
set DEF_OUT [file join $RESULTS_DIR $stem.def]
set V_OUT   [file join $RESULTS_DIR $stem.v]
set SDC_OUT [file join $RESULTS_DIR $stem.sdc]
set PNG_OUT [file join $LOG_DIR $stem.png]

# 2. Restore CTS connectivity and propagated clocks for both tiers.
set iterations [_get DETAILED_ROUTE_END_ITERATION 20]
set route_args [cds_route_args CDS_ROUTE_ARGS]
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN
source $::env(CADENCE_SCRIPTS_DIR)/tier_metrics.tcl

# Older CTS checkpoints can contain the rails but omit new PG terminals.
cds::log_cmd cds::connect_missing_supplies
cds_apply_routing_layers
route_apply_router_setup $iterations
route_propagate_clocks

# 3. CTS already checked placement per die. The default -noPlacementCheck
# avoids rejecting legal overlaps in the merged view.
route_report_nets $LOG_DIR $stem before
cds::log_cmd routeDesign {*}$route_args
route_report_nets $LOG_DIR $stem after

# 4. Keep the native database and the text checkpoint in sync.
cds::log_cmd defOut -netlist -floorplan -routing $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
file copy -force -- $SDC_IN $SDC_OUT
cds::require_outputs [list $DEF_OUT $V_OUT $SDC_OUT]
cds::log_cmd saveDesign $ENC_OUT
set PNG_OUT [cds_stage_image $PNG_OUT route]
cds_write_stage_manifest $RESULTS_DIR $stage $target [dict create \
  def_in $DEF_IN v_in $V_IN sdc_in $SDC_IN def_out $DEF_OUT v_out $V_OUT \
  sdc_out $SDC_OUT enc_out $ENC_OUT png_out $PNG_OUT \
  owner_tier [cts_owner_tier] receive_tier [cts_receive_tier]]
puts "CDS_ROUTE_COMPLETE $stem"
exit
