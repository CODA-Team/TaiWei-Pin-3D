# Route one materialized die or one isolated full stack in a single DRT call.
# HBT endpoints and all original cells/IO are fixed throughout both backends.
proc f3dgr_geometry_snapshot {} {
  set snapshot {}
  set block [ord::get_db_block]
  foreach inst [$block getInsts] {
    lappend snapshot [list instance [$inst getName] [[$inst getMaster] getName] \
      [$inst getOrigin] [$inst getOrient] [$inst getPlacementStatus]]
  }
  foreach term [$block getBTerms] {
    set pins {}
    foreach pin [$term getBPins] {
      set boxes {}
      foreach box [$pin getBoxes] {
        lappend boxes [list [[$box getTechLayer] getName] [$box xMin] [$box yMin] [$box xMax] [$box yMax]]
      }
      lappend pins [list [$pin getPlacementStatus] [lsort $boxes]]
    }
    lappend snapshot [list port [$term getName] [[$term getNet] getName] \
      [$term getIoType] [$term getSigType] [lsort $pins]]
  }
  return [lsort $snapshot]
}

proc f3dgr_check_guide_layers {path allowed_layers} {
  set handle [open $path r]
  set inside 0
  while {[gets $handle line] >= 0} {
    set line [string trim $line]
    if {$line eq "("} { set inside 1; continue }
    if {$line eq ")"} { set inside 0; continue }
    if {!$inside || $line eq ""} { continue }
    if {[llength $line] != 5 || [lindex $line 4] ni $allowed_layers} {
      close $handle
      error "Guide leaves this die's physical routing layers: $line"
    }
  }
  close $handle
}

proc f3dgr_check_fixed_endpoint_policy {} {
  foreach variable {PRE_GLOBAL_ROUTE_TCL POST_DETAIL_ROUTE_TCL} {
    if {[info exists ::env($variable)] && $::env($variable) ne ""} {
      error "F3DGR fixed-endpoint routing does not execute $variable; remove the requested hook"
    }
  }
  set antenna_rounds 0
  if {[info exists ::env(MAX_REPAIR_ANTENNAS_ITER_DRT)] && $::env(MAX_REPAIR_ANTENNAS_ITER_DRT) ne ""} {
    set antenna_rounds $::env(MAX_REPAIR_ANTENNAS_ITER_DRT)
  }
  if {![string is integer -strict $antenna_rounds] || $antenna_rounds < 0} {
    error "MAX_REPAIR_ANTENNAS_ITER_DRT must be a non-negative integer"
  }
  set skip_antennas 0
  foreach variable {SKIP_DRT_REPAIR SKIP_DRT_REPAIR_ANTENNAS} {
    if {[info exists ::env($variable)] && $::env($variable) ne ""} {
      if {$::env($variable) ni {0 1}} { error "$variable must be 0 or 1" }
      if {$::env($variable)} { set skip_antennas 1 }
    }
  }
  if {$antenna_rounds > 0 && !$skip_antennas} {
    error "F3DGR fixed-endpoint routing does not support antenna repair; set MAX_REPAIR_ANTENNAS_ITER_DRT=0 or disable the repair step"
  }
}

proc f3dgr_drt_options {parsed allowed_layers} {
  foreach flag {-distributed -single_step_dr} {
    if {[dict exists $parsed flags $flag]} {
      error "F3DGR fixed-endpoint detailed routing does not support $flag"
    }
  }
  foreach option {-remote_host -remote_port -shared_volume -cloud_size \
                  -repair_pdn_vias -bottom_routing_layer -top_routing_layer \
                  -output_guide_coverage} {
    if {[dict exists $parsed opts $option]} {
      error "F3DGR fixed-endpoint detailed routing does not support $option"
    }
  }
  # Via-in-pin bounds require via-only access/enclosure on the selected pins;
  # they are not routing-layer limits. Keep native defaults unless requested.
  # In particular, mirrored SET pins at the PA top layer need planar access.
  foreach option {-via_in_pin_bottom_layer -via_in_pin_top_layer -via_access_layer} {
    if {[dict exists $parsed opts $option] && [dict get $parsed opts $option] ni $allowed_layers} {
      error "$option must stay within the current die's physical layers"
    }
  }
  if {[dict exists $parsed opts -via_in_pin_bottom_layer] && [dict exists $parsed opts -via_in_pin_top_layer]} {
    set low [lsearch -exact $allowed_layers [dict get $parsed opts -via_in_pin_bottom_layer]]
    set high [lsearch -exact $allowed_layers [dict get $parsed opts -via_in_pin_top_layer]]
    if {$low > $high} { error "Via-in-pin layer bounds are reversed" }
  }
  set access [pin3d_drt_access_from_options $parsed]
  # A fresh DEF needs pin access before guide import. The DRT call then
  # reuses those access points, even when the caller already supplied this flag.
  dict set parsed flags -no_pin_access 1
  return [dict create route_args [pin3d_route_options_to_list $parsed] \
                     access_args [dict get $access args]]
}

proc f3dgr_grid_patterns {} {
  set grid [[ord::get_db_block] getGCellGrid]
  if {$grid eq "NULL" || [$grid getNumGridPatternsX] != 1 || [$grid getNumGridPatternsY] != 1} {
    error "Expected one GCell pattern per axis for split DRT"
  }
  return [list [$grid getGridPatternX 0] [$grid getGridPatternY 0]]
}

proc f3dgr_restore_grid {expected} {
  # read_guides guesses each pitch from the most frequent guide dimension.
  # A guide spanning two tiles must not double the pitch used by TritonRoute.
  set inferred [f3dgr_grid_patterns]
  if {$inferred ne $expected} {
    set grid [[ord::get_db_block] getGCellGrid]
    $grid resetGrid
    $grid addGridPatternX {*}[lindex $expected 0]
    $grid addGridPatternY {*}[lindex $expected 1]
    if {[f3dgr_grid_patterns] ne $expected} { error "Could not restore the per-die DRT grid" }
  }
  puts "INFO(F3DGR): split GCell grid in DBU, inferred=$inferred selected=$expected"
}

# Begin route execution.
source [file join [file dirname [info script]] .. scripts_openroad route_options.tcl]
if {![info exists ::env(F3DGR_DIE_DIR)]} {
  error "F3DGR_DIE_DIR must name a materialized die directory"
}
set f3dgr_die_dir [file normalize $::env(F3DGR_DIE_DIR)]
source [file join $f3dgr_die_dir config.tcl]
if {[info exists f3dgr_stack_barrier]} {
  if {$f3dgr_grt_engine ne "f3dgr" || ![info exists ::env(PIN3D_DRT_BARRIER)] ||
      $::env(PIN3D_DRT_BARRIER) ne $f3dgr_stack_barrier} {
    error "DRT requires matching Pin3D layer isolation"
  }
} elseif {[info exists ::env(PIN3D_DRT_BARRIER)]} {
  error "Unexpected stack barrier for a per-die input"
}
if {$f3dgr_grt_engine ne "f3dgr"} { error "Expected F3DGR guides" }
f3dgr_check_fixed_endpoint_policy
set f3dgr_iteration_override ""
if {[info exists ::env(F3DGR_DRT_ITERATIONS)] && $::env(F3DGR_DRT_ITERATIONS) ne ""} {
  set f3dgr_iteration_override $::env(F3DGR_DRT_ITERATIONS)
  puts "INFO(F3DGR): F3DGR_DRT_ITERATIONS=$f3dgr_iteration_override overrides the iteration limit from defaults or DETAILED_ROUTE_ARGS"
}
set f3dgr_drt_options [f3dgr_drt_options \
  [pin3d_parse_drt_options [pin3d_drt_route_options $f3dgr_iteration_override]] \
  $f3dgr_allowed_layers]
set f3dgr_route_args [dict get $f3dgr_drt_options route_args]
puts "INFO(F3DGR): fixed-endpoint routing; no placement, sizing, antenna or PDN-via repairs"
puts "INFO(F3DGR): DRT options: $f3dgr_route_args"
foreach lef $f3dgr_lefs { read_lef $lef }
read_def [file join $f3dgr_die_dir input.def]
if {[info exists f3dgr_split]} { set f3dgr_input_grid [f3dgr_grid_patterns] }
if {[info exists ::env(F3DGR_THREADS)]} { set_thread_count $::env(F3DGR_THREADS) }
set f3dgr_original_geometry [f3dgr_geometry_snapshot]
set_routing_layers -signal ${f3dgr_min_layer}-${f3dgr_max_layer} -clock ${f3dgr_min_layer}-${f3dgr_max_layer}
set f3dgr_access_start [clock milliseconds]
pin_access {*}[dict get $f3dgr_drt_options access_args]
set f3dgr_access_seconds [expr {([clock milliseconds]-$f3dgr_access_start)/1000.0}]
set f3dgr_grt_seconds 0.0
set f3dgr_grt_executed false
if {[f3dgr_geometry_snapshot] ne $f3dgr_original_geometry} {
  error "Pin access changed fixed HBT, IO, or instance geometry"
}
f3dgr_check_guide_layers [file join $f3dgr_die_dir route.guide] $f3dgr_allowed_layers
# Include the mirrored upper terminal plane when reconstructing guide access.
set_routing_layers -signal ${f3dgr_min_layer}-${f3dgr_pin_max_layer} -clock ${f3dgr_min_layer}-${f3dgr_pin_max_layer}
read_guides [file join $f3dgr_die_dir route.guide]
if {[info exists f3dgr_input_grid]} { f3dgr_restore_grid $f3dgr_input_grid }
set f3dgr_drt_start [clock milliseconds]
detailed_route -output_drc [file join $f3dgr_die_dir drc.rpt] \
  -output_maze [file join $f3dgr_die_dir maze.log] {*}$f3dgr_route_args
set f3dgr_drc [detailed_route_num_drvs]
set f3dgr_routed [design_is_routed]
set f3dgr_drt_seconds [expr {([clock milliseconds]-$f3dgr_drt_start)/1000.0}]
if {[f3dgr_geometry_snapshot] ne $f3dgr_original_geometry} {
  error "Detailed routing changed fixed HBT, IO, or instance geometry"
}
set f3dgr_status [open [file join $f3dgr_die_dir route_status.json] w]
puts $f3dgr_status "{\"design_is_routed\": [expr {$f3dgr_routed ? {true} : {false}}], \"drc_count\": $f3dgr_drc, \"grt_engine\": \"$f3dgr_grt_engine\", \"grt_executed\": $f3dgr_grt_executed, \"grt_seconds\": $f3dgr_grt_seconds, \"drt_seconds\": $f3dgr_drt_seconds, \"pin_access_seconds\": $f3dgr_access_seconds, \"fixed_geometry_unchanged\": true}"
close $f3dgr_status
if {!$f3dgr_routed} { error "F3DGR die has unrouted nets" }
write_def [file join $f3dgr_die_dir routed.def]
