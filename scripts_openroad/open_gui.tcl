# Open a saved OpenROAD checkpoint for interactive inspection.
# open_gui.sh resolves the design, constraints and technology before launch.
# Avoid the implementation loader here. It can reconnect supply pins.
source $::env(OPENROAD_SCRIPTS_DIR)/read_liberty.tcl
set design_file $::env(GUI_DESIGN_FILE)
set sdc_file    $::env(GUI_SDC_FILE)

# ODB carries its technology. DEF needs the selected platform's LEFs.
switch [file extension $design_file] {
  .odb { read_db $design_file }
  .def {
    foreach lef $::env(LEF_FILES) { read_lef $lef }
    read_def $design_file
  }
  default { error "Unsupported OpenROAD checkpoint: $design_file" }
}

read_sdc $sdc_file
if {[file isfile $::env(PLATFORM_DIR)/derate.tcl]} {
  source $::env(PLATFORM_DIR)/derate.tcl
}
if {[info exists ::env(SET_RC_TCL)] && [file isfile $::env(SET_RC_TCL)]} {
  source $::env(SET_RC_TCL)
}

# Restore the module browser hierarchy in memory. Never save over the input.
source $::env(OPENROAD_SCRIPTS_DIR)/build_hierarchy.tcl
::hier_builder::rebuild_db_hierarchy_from_block
puts "INFO(GUI): loaded $design_file"
gui::show
