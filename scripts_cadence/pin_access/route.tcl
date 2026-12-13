# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# cds-route | Cell-Flip route. Check mapped anchors, route the original stack and stage 5_route.
# run.sh supplies the isolated inputs and checks the completion marker.
source [file join $::env(PA_SCRIPT_DIR) db_audit.tcl]

# Install the pass-specific technology before reading the cell LEFs.
set work $::env(PA_WORK)
set upper_suffix [pa_read [file join $work upper_suffix.txt]]
set lower_suffix [pa_read [file join $work lower_suffix.txt]]
pa_use_tech_lef [pa_read [file join $work route.lef.path]]
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/route_options.tcl
set DEF_IN  [_get PA_DEF_IN]
set V_IN    [_get PA_V_IN]
set SDC_IN  [_get PA_SDC_IN]
set output  [_get PA_OUTPUT]
set DEF_OUT [file join $output 5_route.def]
set V_OUT   [file join $output 5_route.v]
set SDC_OUT [file join $output 5_route.sdc]
set ENC_OUT [file join $output ${DESIGN}_postRoute.enc]
set PNG_OUT [file join $work 5_route.png]

set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN
cds::log_cmd pa_connect_supplies $lower_suffix $upper_suffix
cds_apply_routing_layers
route_propagate_clocks

# Validate FIXED access vias before the router can change their state.
set prefix [file join $work injected]
set route_args [cds_route_args CDS_ROUTE_ARGS]
set skip_repair [cds_skip SKIP_CDS_ROUTE_REPAIR]
set drc_eco [cds_boolean CDS_ROUTE_DRC_ECO 1]
route_apply_router_setup [_get DETAILED_ROUTE_END_ITERATION 20]
pa_drc $prefix
pa_snapshot $prefix $upper_suffix -vias_only
cds::log_cmd defOut -netlist -floorplan -routing $prefix.def
cds_stage_image [file join $work 5_pa_injected.png] route
set anchors [file join $::env(PA_SCRIPT_DIR) anchors.py]
puts [cds::log_cmd exec $::env(PA_PYTHON) $anchors precheck $work]

# When rebuilding clock wiring, keep the mapped clock anchors FIXED.
if {[file isfile [file join $work cts original.def]]} {
  cds::log_cmd setNanoRouteMode -route_fix_clock_nets true
}
cds::log_cmd routeDesign {*}$route_args
if {!$skip_repair && $drc_eco} {
  cds_verify_drc -limit 0 -report [file join $work route.before_eco.all.rpt]
  cds::log_cmd ecoRoute -fix_drc
}

# Skipping the ECO still requires the full route audit.
set prefix [file join $work routed]
pa_drc $prefix
pa_connectivity $prefix
pa_snapshot $prefix $upper_suffix -include_pg
cds::log_cmd defOut -netlist -floorplan -routing $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
file copy -force -- $SDC_IN $SDC_OUT
cds::require_outputs [list $DEF_OUT $V_OUT $SDC_OUT]
cds::log_cmd saveDesign $ENC_OUT
cds_stage_image $PNG_OUT route

puts "PIN_ACCESS_STAGE_COMPLETE route"
exit
