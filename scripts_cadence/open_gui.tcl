# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# Open a saved Innovus checkpoint for interactive inspection.
# Use the same technology, power nets and timing views as the physical stages.
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
set design_file $::env(GUI_DESIGN_FILE)
set netlist     $::env(GUI_VERILOG_FILE)
set sdc         $::env(GUI_SDC_FILE)
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl

# A native ENC stores the complete database. For a text handoff import its
# matching Verilog and DEF without running placement, repair or routing.
switch [file extension $design_file] {
  .dat {
    cds_init_globals $netlist
    cds::log_cmd restoreDesign $design_file $DESIGN
    cds_set_runtime_process
  }
  .def { cds_load_design $netlist $sdc $design_file }
  default { error "Unsupported Innovus checkpoint: $design_file" }
}

win
fit
puts "INFO(GUI): loaded $design_file"
puts "INFO(GUI): type resume in the Innovus console to release this script."
suspend
