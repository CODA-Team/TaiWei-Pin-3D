# ============================================================
# io_place_helpers.tcl
# Shared IO placement setup/helpers split out from io_place.tcl.
# ============================================================
proc io_port_names {port_objects} {
  set names {}
  foreach port $port_objects {
    lappend names [get_full_name $port]
  }
  return [lsort -dictionary $names]
}

proc _io_dbu {} {
  set db [ord::get_db]
  if {$db eq "NULL"} {
    error "OpenDB is not initialized."
  }
  set tech [odb::dbDatabase_getTech $db]
  if {$tech eq "NULL"} {
    error "OpenDB tech is not available."
  }
  return [odb::dbTech_getDbUnitsPerMicron $tech]
}

proc _io_layer {layer_name} {
  set db [ord::get_db]
  if {$db eq "NULL"} {
    error "OpenDB is not initialized."
  }
  set tech [odb::dbDatabase_getTech $db]
  if {$tech eq "NULL"} {
    error "OpenDB tech is not available."
  }
  set layer [odb::dbTech_findLayer $tech $layer_name]
  if {$layer eq "NULL"} {
    error "Routing layer '$layer_name' was not found."
  }
  return $layer
}

# The distance between tracks is measured perpendicular to the wires.
proc _io_layer_pitch_um {layer_name} {
  set layer [_io_layer $layer_name]
  if {[$layer getDirection] eq "HORIZONTAL"} {
    set pitch [$layer getPitchY]
  } else {
    set pitch [$layer getPitchX]
  }
  if {$pitch <= 0} { error "No routing pitch on $layer_name" }
  return [expr {double($pitch) / [_io_dbu]}]
}

proc io_corner_margin {hor_layer ver_layer tracks} {
  return [expr {$tracks * max([_io_layer_pitch_um $hor_layer], [_io_layer_pitch_um $ver_layer])}]
}

# PPL owns the exact track and blockage checks. This pitch-based estimate
# can differ by a few slots due to track offsets and end points.
proc io_report_capacity {label pins hor_layer ver_layer margin tracks} {
  lassign [ord::get_die_area] lx ly ux uy
  set step_x [expr {$tracks * [_io_layer_pitch_um $ver_layer]}]
  set step_y [expr {$tracks * [_io_layer_pitch_um $hor_layer]}]
  set horizontal_edge [expr {max(0, int(floor(($ux-$lx-2*$margin)/$step_x)))}]
  set vertical_edge [expr {max(0, int(floor(($uy-$ly-2*$margin)/$step_y)))}]
  set total [expr {2*($horizontal_edge+$vertical_edge)}]
  puts "IO-LAYERS\[$label\]: top_bottom=$ver_layer left_right=$hor_layer"
  puts "IO-CAPACITY\[$label\]: estimated=$total pins=[llength $pins] tracks=$tracks corner_um=$margin"
  if {$total < [llength $pins]} {
    puts stderr "WARNING: $label IO exceeds estimated capacity. Checking actual slots in PPL."
  }
}

proc io_signal_ports {} {
  set ports [concat [io_port_names [all_inputs]] [io_port_names [all_outputs]]]
  return [sanitize_ports $ports $ports]
}

proc has_bits {base all_list} {
  foreach q $all_list {
    if {[string match "${base}\[*]" $q]} {
      return 1
    }
  }
  return 0
}

proc sanitize_ports {ports all_ports} {
  set keep {}
  array set seen {}
  foreach p $ports {
    if {[regexp -nocase {^(VDD|VSS|VDDA|VSSA|VCCD|VSSD|PWR|GND)} $p]} {
      continue
    }
    if {[regexp {\[[0-9]+\]} $p]} {
      if {![info exists seen($p)]} {
        set seen($p) 1
        lappend keep $p
      }
      continue
    }
    if {[has_bits $p $all_ports]} {
      continue
    }
    if {![info exists seen($p)]} {
      set seen($p) 1
      lappend keep $p
    }
  }
  return [lsort -dictionary -unique $keep]
}
