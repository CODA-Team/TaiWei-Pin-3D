# Shared placement pass for standalone 2D and legacy per-die legalization.
# The caller resolves repair options. DPL and checks run in every mode.
source $::env(OPENROAD_SCRIPTS_DIR)/detailed_placement_utils.tcl

proc legacy_opt_lg_design {skip_timing skip_ties} {
  log_cmd estimate_parasitics -placement
  if {!$skip_timing} {
    repair_timing_helper
  }
  if {!$skip_ties} {
    foreach spec [list $::env(TIELO_CELL_AND_PORT) $::env(TIEHI_CELL_AND_PORT)] {
      lassign $spec cell port
      set lib_cell [lindex [get_lib_cell $cell] 0]
      set lib [get_name [get_property $lib_cell library]]
      log_cmd repair_tie_fanout -separation 5 $lib/$cell/$port
    }
  }

  set padding $::env(CELL_PAD_IN_SITES_DETAIL_PLACEMENT)
  log_cmd set_placement_padding -global -left $padding -right $padding
  pin3d_detailed_placement
  log_cmd improve_placement
  log_cmd optimize_mirroring
  pin3d_detailed_placement
  log_cmd check_placement -verbose
  log_cmd estimate_parasitics -placement
}
