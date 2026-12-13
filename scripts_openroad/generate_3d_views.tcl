# ============================================================
# generate_3d_views.tcl (ord-pre, rebuild views from a saved partition)
# Map the optimized 2D netlist onto upper and bottom masters.
# Input:  2_3_physical_synth.v/.def, 1_synth.sdc, partition.txt, map.json.
# Output: <design>_3D.fp.v/.def. The next stage reads the mapped netlist.
# ============================================================

source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/json_lite.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/partition_io.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/generate_3d_views_utils.tcl

# 1. Resolve the matching netlist, constraints and tier assignments.
proc ::pin3d::resolve_run_inputs {} {
  foreach {env_name err_code} {RESULTS_DIR 113 PLATFORM_DIR 114 DESIGN_NAME 115} {
    if {![info exists ::env($env_name)] || $::env($env_name) eq ""} {
      utl::error PIN3D $err_code "$env_name is not set."
    }
  }

  set input_name [_get ORD_PARTITION_INPUT 2_3_physical_synth]
  return [dict create \
    partition_path [file join $::env(RESULTS_DIR) partition.txt] \
    cell_map_path [file join $::env(PLATFORM_DIR) map.json] \
    def_in [file join $::env(RESULTS_DIR) "${input_name}.def"] \
    v_in [file join $::env(RESULTS_DIR) "${input_name}.v"] \
    sdc_in [file join $::env(RESULTS_DIR) 1_synth.sdc] \
    v_out [file join $::env(RESULTS_DIR) "${::env(DESIGN_NAME)}_3D.fp.v"] \
    def_out [file join $::env(RESULTS_DIR) "${::env(DESIGN_NAME)}_3D.fp.def"]]
}

# Loading the DEF preserves hierarchical instance names that can change
# during Verilog linking. Flat designs use the synthesis netlist directly.
proc ::pin3d::load_seed_design {run_inputs} {
  set def_in [dict get $run_inputs def_in]
  set v_in [dict get $run_inputs v_in]
  set sdc_in [dict get $run_inputs sdc_in]

  if {[file exists $def_in] && [::pin3d::netlist_has_hier_instance_names $v_in]} {
    ::pin3d::log "Loading placed 2D DEF snapshot: $def_in (detected hierarchical instance names in $v_in)"
    load_design $def_in $sdc_in "Generate 3D views"
    return
  }

  if {[file exists $def_in]} {
    ::pin3d::log "Using netlist load: $v_in (no hierarchical instance names detected)"
  } else {
    ::pin3d::log "Placed 2D DEF snapshot not found; falling back to netlist load: $v_in"
  }
  load_design $v_in $sdc_in "Generate 3D views"
}

# ----------------------------------------------------------------------
# Main entry
# ----------------------------------------------------------------------

proc ::pin3d::run {} {
  # 2. Read the 2D design with both 2D and 3D masters available.
  set run_inputs [::pin3d::resolve_run_inputs]
  set part_map [::pin3d::parse_partition_file [dict get $run_inputs partition_path]]
  set cell_map [::pin3d::parse_cell_map [dict get $run_inputs cell_map_path]]
  ::pin3d::configure_mixed_library_view
  ::pin3d::load_seed_design $run_inputs

  set ties [list $::env(UPPER_TIEHI_CELL_AND_PORT) $::env(BOTTOM_TIEHI_CELL_AND_PORT) \
                 $::env(UPPER_TIELO_CELL_AND_PORT) $::env(BOTTOM_TIELO_CELL_AND_PORT)]
  ::pin3d::map_and_write $run_inputs $part_map $cell_map $ties
}

if {![info exists ::env(PIN3D_NO_AUTORUN)] || $::env(PIN3D_NO_AUTORUN) eq "" || $::env(PIN3D_NO_AUTORUN) eq "0"} {
  ::pin3d::run
  exit
}
