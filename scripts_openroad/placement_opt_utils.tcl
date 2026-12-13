# ============================================================
# placement_opt_utils.tcl
# Preserve input locks across tier-local placement and routing repairs.
# ============================================================

# Capture explicitly locked instances/nets from the loaded checkpoint.
# Return a dict keyed by object type and name, not transient ODB handles.
proc pin3d_capture_placement_locks {} {
  set input_locks [dict create instances {} nets {}]
  set block [ord::get_db_block]
  foreach {kind objects} [list instances [$block getInsts] nets [$block getNets]] {
    foreach object $objects {
      if {[$object isDoNotTouch]} {
        dict set input_locks $kind [$object getName] 1
      }
    }
  }
  return $input_locks
}

# Restore input locks after applying a tier policy. At the end of placement,
# -release_tier_locks also removes protections introduced during the stage.
proc pin3d_restore_placement_locks {input_locks {mode ""}} {
  if {$mode ni {"" -release_tier_locks}} {
    error "Unknown lock restoration mode: $mode"
  }
  set block [ord::get_db_block]
  if {$mode eq "-release_tier_locks"} {
    foreach {kind objects} [list instances [$block getInsts] nets [$block getNets]] {
      foreach object $objects {
        set locked [dict exists $input_locks $kind [$object getName]]
        if {[$object isDoNotTouch] != $locked} {
          $object setDoNotTouch $locked
        }
      }
    }
  } else {
    foreach {kind finder} {instances findInst nets findNet} {
      dict for {name locked} [dict get $input_locks $kind] {
        set object [$block $finder $name]
        if {$object ni {"" NULL}} {
          $object setDoNotTouch $locked
        }
      }
    }
  }
}

# Resolve the active tier's (cell, port) pair to a Liberty pin.
proc pin3d_tie_lib_pin {spec} {
  lassign $spec cell port
  set lib_cell [lindex [get_lib_cell $cell] 0]
  set lib [get_name [get_property $lib_cell library]]
  return $lib/$cell/$port
}
