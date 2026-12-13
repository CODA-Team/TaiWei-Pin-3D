# The 2D and pre-partition flows also use the native placement code below.
if {[info exists stage_name] && $stage_name in {macro-upper macro-bottom}
    && [info exists ::env(PIN3D_MACRO_PLACER)]} {
  set placer [string tolower $::env(PIN3D_MACRO_PLACER)]
  if {$placer eq "mage"} {
    source [file join [file dirname [info script]] mage_macro_place.tcl]
    return
  }
  if {$placer ni {{} rtlmp}} {
    error "Unknown PIN3D_MACRO_PLACER: $placer"
  }
}

set place_density [calculate_placement_density]
if { [find_macros] != "" } {
  if { ![env_var_exists_and_non_empty RTLMP_RPT_DIR] } {
    set ::env(RTLMP_RPT_DIR) "$::env(OBJECTS_DIR)/rtlmp"
  }

  set macro_tier [expr {[info exists stage_name] && $stage_name eq "macro-bottom" ? "bottom" : "upper"}]
  lassign [pin3d_macro_place_halo_for_tier $macro_tier] halo_x halo_y
  puts "INFO(OR): rtl_macro_placer tier=$macro_tier halo_x=$halo_x halo_y=$halo_y"

  # RTLMP_ARGS replaces the complete native list, including halo and density.
  set rtlmp_args [get_env_args RTLMP_ARGS]
  if {![llength $rtlmp_args]} {
    append_env_var rtlmp_args RTLMP_MAX_LEVEL -max_num_level 1
    append_env_var rtlmp_args RTLMP_MAX_INST -max_num_inst 1
    append_env_var rtlmp_args RTLMP_MIN_INST -min_num_inst 1
    append_env_var rtlmp_args RTLMP_MAX_MACRO -max_num_macro 1
    append_env_var rtlmp_args RTLMP_MIN_MACRO -min_num_macro 1
    lappend rtlmp_args -halo_width $halo_x -halo_height $halo_y
    append_env_var rtlmp_args RTLMP_RPT_DIR -report_directory 1
    lappend rtlmp_args -target_util $place_density
  }
  log_cmd rtl_macro_placer {*}$rtlmp_args
  set block [ord::get_db_block]
  foreach inst [$block getInsts] {
    if { [[$inst getMaster] getType] == "BLOCK" } {
      $inst setPlacementStatus "FIRM"
    }
  }
} else {
  puts "No macros found: Skipping macro_placement"
}
