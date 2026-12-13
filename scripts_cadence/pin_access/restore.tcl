# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# cds-route | Cell-Flip restore. Reopen the staged ENC and audit the exact saved routes.
# run.sh supplies the isolated inputs and checks the completion marker.
source [file join $::env(PA_SCRIPT_DIR) db_audit.tcl]

# Install the pass-specific technology before reading the cell LEFs.
set work $::env(PA_WORK)
set upper_suffix [pa_read [file join $work upper_suffix.txt]]
pa_use_tech_lef [pa_read [file join $work route.lef.path]]
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
set V_IN    [_get PA_V_IN]
set SDC_IN  [_get PA_SDC_IN]
set output  [_get PA_OUTPUT]

set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl

set ENC_IN [_get PA_ENC_IN]
set prefix [file join $work restored]
cds_init_globals $V_IN
cds::log_cmd setMultiCpuUsage -localCpu [_get NUM_CORES 16]
cds::log_cmd restoreDesign $ENC_IN $DESIGN
cds_set_runtime_process
pa_drc $prefix
pa_connectivity $prefix
pa_snapshot $prefix $upper_suffix -include_pg
cds::log_cmd defOut -netlist -floorplan -routing $prefix.def

# The staged manifest points to final paths, including the original CTS.
set results [_get RESULTS_DIR]
set images {}
set PNG_OUT ""
foreach snapshot {5_pa_harvest.png 5_pa_injected.png 5_route.png} {
  if {![file isfile [file join $work $snapshot]]} { continue }
  set path [file join [_get LOG_DIR] $snapshot]
  lappend images $path
  if {$snapshot eq "5_route.png"} { set PNG_OUT $path }
}
cds_write_stage_manifest $output route-legacy cds-route [dict create \
  def_in [file join $results 4_cts.def] v_in [file join $results 4_cts.v] \
  sdc_in [file join $results 4_cts.sdc] def_out [file join $results 5_route.def] \
  v_out [file join $results 5_route.v] sdc_out [file join $results 5_route.sdc] \
  enc_out [file join [_get OBJECTS_DIR] ${DESIGN}_postRoute.enc] \
  png_out $PNG_OUT images $images]

puts "PIN_ACCESS_STAGE_COMPLETE restore"
exit
