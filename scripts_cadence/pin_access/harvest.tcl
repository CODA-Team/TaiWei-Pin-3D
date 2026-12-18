# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# cds-route | Harvest upper access vias on the reversed stack.
# run.sh supplies the isolated inputs and checks the completion marker.
source [file join $::env(PA_SCRIPT_DIR) db_audit.tcl]

# Install the pass-specific technology before reading the cell LEFs.
set start_ms [clock milliseconds]
set work $::env(PA_WORK)
set upper_suffix [pa_read [file join $work upper_suffix.txt]]
set lower_suffix [pa_read [file join $work lower_suffix.txt]]
pa_use_tech_lef [pa_read [file join $work harvest.lef.path]]
# The original deck describes the forward stack. Never reuse it in reverse.
if {[string equal -nocase $::env(CDS_RC_MODE) qrc]} {
  set qrc_path [file join $work harvest.qrc.path]
  if {![file isfile $qrc_path]} { error "Layer-Flip in QRC mode requires harvest_qrc for the reversed stack" }
  set reverse_qrc [pa_read $qrc_path]
  if {$reverse_qrc in $::env(QRC_FILE)} { error "The reversed stack requires a distinct QRC deck" }
  set ::env(QRC_FILE) $reverse_qrc
}
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/route_options.tcl
set DEF_IN  [_get PA_DEF_IN]
set V_IN    [_get PA_V_IN]
set SDC_IN  [_get PA_SDC_IN]

set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN
cds::log_cmd pa_connect_supplies $lower_suffix $upper_suffix
# Only this process uses the reverse stack. Keep both bound names physical.
set bottom $::env(MIN_ROUTING_LAYER)
set ::env(MIN_ROUTING_LAYER) $::env(MAX_ROUTING_LAYER)
set ::env(MAX_ROUTING_LAYER) $bottom
cds_apply_routing_layers
route_propagate_clocks

# The upper masters keep their names and are now at the bottom of the stack.
set prefix [file join $work harvest]
set route_args [cds_route_args CDS_PIN_ACCESS_ROUTE_ARGS]
# At iteration 0, keep the initial physical route and skip timing/SI
# optimization. Only nets touching the original upper cells are routed.
set iterations [_get CDS_PIN_ACCESS_ITERATIONS 1]
lassign [pa_read [file join $work harvest.options]] auto_via swap_vias harvest_eco
if {$auto_via ne "inherit"} { set ::env(CDS_ROUTE_USE_AUTO_VIA) $auto_via }
route_apply_router_setup $iterations -harvest
# Avoid optimizing redundant vias against temporary wires that will be discarded.
if {!$swap_vias} {
  cds::log_cmd setNanoRouteMode -droutePostRouteSwapVia false
}
cds::log_cmd pa_harvest_net_policy $prefix $upper_suffix
set route_ms [clock milliseconds]
cds::log_cmd routeDesign {*}$route_args
if {$harvest_eco && ![cds_skip SKIP_CDS_ROUTE_REPAIR]} {
  cds::log_cmd ecoRoute -fix_drc
}
set audit_ms [clock milliseconds]
cds_stage_image [file join $work 5_pa_harvest.png] route
pa_drc $prefix
pa_connectivity $prefix
pa_snapshot $prefix $upper_suffix
cds::log_cmd defOut -netlist -floorplan -routing $prefix.def

puts "INFO(CDS): harvest setup_ms=[expr {$route_ms - $start_ms}] route_ms=[expr {$audit_ms - $route_ms}] audit_ms=[expr {[clock milliseconds] - $audit_ms}]"
puts "PIN_ACCESS_STAGE_COMPLETE harvest"
exit
