# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# cds-route | Cell-Flip harvest. Harvest upper access vias from the flipped CTS input.
# run.sh supplies the isolated inputs and checks the completion marker.
source [file join $::env(PA_SCRIPT_DIR) db_audit.tcl]

# Install the pass-specific technology before reading the cell LEFs.
set start_ms [clock milliseconds]
set work $::env(PA_WORK)
set upper_suffix [pa_read [file join $work upper_suffix.txt]]
set lower_suffix [pa_read [file join $work lower_suffix.txt]]
pa_use_tech_lef [pa_read [file join $work harvest.lef.path]]
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/route_options.tcl
set DEF_IN  [_get PA_DEF_IN]
set V_IN    [_get PA_V_IN]
set SDC_IN  [_get PA_SDC_IN]

set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN
cds::log_cmd pa_connect_supplies $lower_suffix $upper_suffix
cds_apply_routing_layers
route_propagate_clocks

# Flipping puts upper pin targets on lower masters for access routing.
set prefix [file join $work harvest]
set route_args [cds_route_args CDS_PIN_ACCESS_ROUTE_ARGS]
# At iteration 0, keep the initial physical route and skip timing/SI
# optimization. Only nets touching the flipped target cells are routed.
set iterations [_get CDS_PIN_ACCESS_ITERATIONS 1]
route_apply_router_setup $iterations -harvest
cds::log_cmd pa_harvest_net_policy $prefix $lower_suffix
set route_ms [clock milliseconds]
cds::log_cmd routeDesign {*}$route_args
set audit_ms [clock milliseconds]
cds_stage_image [file join $work 5_pa_harvest.png] route
pa_drc $prefix
pa_connectivity $prefix
pa_snapshot $prefix $lower_suffix
cds::log_cmd defOut -netlist -floorplan -routing $prefix.def

puts "INFO(CDS): harvest setup_ms=[expr {$route_ms - $start_ms}] route_ms=[expr {$audit_ms - $route_ms}] audit_ms=[expr {[clock milliseconds] - $audit_ms}]"
puts "PIN_ACCESS_STAGE_COMPLETE harvest"
exit
