# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-route | Route both tiers from the 4_cts.{def,v,sdc} checkpoint.
# With Layer-Flip, pin_access/run.sh first runs harvest.tcl and maps
# upper pin vias into seeded.def. This pass routes around those anchors.
# 5_route is published after the route audit. cds-route-only instead
# writes 5_0_route for the independent tiered postRoute ECO flow.
# ============================================================

# 1. Select the technology before loading either tier's cell libraries.
set use_pa [expr {[info exists ::env(PA_PASS)] && $::env(PA_PASS) eq "route"}]
if {$use_pa} {
  source $::env(PA_SCRIPT_DIR)/db_audit.tcl
  set work $::env(PA_WORK)
  set upper_suffix [pa_read [file join $work upper_suffix.txt]]
  set lower_suffix [pa_read [file join $work lower_suffix.txt]]
  pa_use_tech_lef [pa_read [file join $work route.lef.path]]
}
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/cts_stage_common.tcl
source $::env(CADENCE_SCRIPTS_DIR)/route_options.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tier_metrics.tcl

# 2. A Layer-Flip run stages all outputs until the route audit passes.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set OBJECTS_DIR [_get OBJECTS_DIR]
set output_mode [_get CDS_ROUTE_OUTPUT final]
if {$use_pa} {
  set DEF_IN [_get PA_DEF_IN]
  set V_IN   [_get PA_V_IN]
  set SDC_IN [_get PA_SDC_IN]
  set output [_get PA_OUTPUT]
  set OBJECTS_DIR $output
  set image_dir $work
} else {
  set DEF_IN [file join $RESULTS_DIR 4_cts.def]
  set V_IN   [file join $RESULTS_DIR 4_cts.v]
  set SDC_IN [file join $RESULTS_DIR 4_cts.sdc]
  set output $RESULTS_DIR
  set image_dir $LOG_DIR
}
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
set DEF_OUT [file join $output $stem.def]
set V_OUT   [file join $output $stem.v]
set SDC_OUT [file join $output $stem.sdc]
set PNG_OUT [file join $image_dir $stem.png]

# 3. Restore CTS, reconnect power pins and propagate clocks.
set iterations [_get DETAILED_ROUTE_END_ITERATION 20]
set route_args [cds_route_args CDS_ROUTE_ARGS]
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN
if {$use_pa} {
  cds::log_cmd pa_connect_supplies $lower_suffix $upper_suffix
} else {
  cds::log_cmd cds::connect_missing_supplies
}
cds_apply_routing_layers
route_apply_router_setup $iterations
route_propagate_clocks

# 4. Check the imported FIXED geometry before NanoRoute touches any wire.
# Clock pins can have mapped anchors even when the input has no clock wires.
if {$use_pa} {
  set prefix [file join $work injected]
  pa_drc $prefix
  pa_snapshot $prefix $upper_suffix -vias_only
  cds::log_cmd defOut -netlist -floorplan -routing $prefix.def
  cds_stage_image [file join $work 5_pa_injected.png] route
  set anchors [file join $::env(PA_SCRIPT_DIR) anchors.py]
  puts [cds::log_cmd exec $::env(PA_PYTHON) $anchors precheck $work]
  # Supported by both Innovus 21.39 and 25.12; the snake_case name is newer.
  cds::log_cmd setNanoRouteMode -routeDesignFixClockNets true
}

# 5. Route once on the original masters and audit the post-ECO result.
route_report_nets $LOG_DIR $stem before
cds::log_cmd routeDesign {*}$route_args
if {$use_pa} {
  if {![cds_skip SKIP_CDS_ROUTE_REPAIR] && [cds_boolean CDS_ROUTE_DRC_ECO 1]} {
    cds_verify_drc -limit 0 -report [file join $work route.before_eco.all.rpt]
    cds::log_cmd ecoRoute -fix_drc
  }
  set prefix [file join $work routed]
  pa_drc $prefix
  pa_connectivity $prefix
  pa_snapshot $prefix $upper_suffix
}
route_report_nets $LOG_DIR $stem after

# 6. Save both checkpoints. Record public paths even when staging for Layer-Flip.
cds::log_cmd defOut -netlist -floorplan -routing $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
file copy -force -- $SDC_IN $SDC_OUT
cds::require_outputs [list $DEF_OUT $V_OUT $SDC_OUT]
cds::log_cmd saveDesign $ENC_OUT
set PNG_OUT [cds_stage_image $PNG_OUT route]
if {$use_pa} {
  set images {}
  set PNG_OUT ""
  foreach snapshot {5_pa_harvest.png 5_pa_injected.png 5_route.png} {
    if {![file isfile [file join $work $snapshot]]} { continue }
    set path [file join $LOG_DIR $snapshot]
    lappend images $path
    if {$snapshot eq "5_route.png"} { set PNG_OUT $path }
  }
  cds_write_stage_manifest $output $stage $target [dict create \
    def_in [file join $RESULTS_DIR 4_cts.def] v_in [file join $RESULTS_DIR 4_cts.v] \
    sdc_in [file join $RESULTS_DIR 4_cts.sdc] def_out [file join $RESULTS_DIR $stem.def] \
    v_out [file join $RESULTS_DIR $stem.v] sdc_out [file join $RESULTS_DIR $stem.sdc] \
    enc_out [file join [_get OBJECTS_DIR] [file tail $ENC_OUT]] \
    png_out $PNG_OUT images $images]
  puts "PIN_ACCESS_STAGE_COMPLETE route"
  exit
}
cds_write_stage_manifest $RESULTS_DIR $stage $target [dict create \
  def_in $DEF_IN v_in $V_IN sdc_in $SDC_IN def_out $DEF_OUT v_out $V_OUT \
  sdc_out $SDC_OUT enc_out $ENC_OUT png_out $PNG_OUT \
  owner_tier [cts_owner_tier] receive_tier [cts_receive_tier]]
puts "CDS_ROUTE_COMPLETE $stem"
exit
