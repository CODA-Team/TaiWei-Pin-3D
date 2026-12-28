# Bounded recovery for the two 2D flows. Never run placement improvement on
# the partially legalized database left behind by DPL-0036.

proc pin3d_validate_2d_displacement {limits name} {
  if {$limits eq ""} { return }
  if {[llength $limits] != 2} {
    error "$name requires two positive integer distances in microns: {x y}"
  }
  foreach limit $limits {
    if {![string is integer -strict $limit] || $limit <= 0} {
      error "$name requires two positive integer distances in microns: {x y}"
    }
  }
}

proc pin3d_capture_2d_placement {} {
  set snapshot {}
  foreach inst [[ord::get_db_block] getInsts] {
    lappend snapshot [list $inst [$inst getLocation] [$inst getOrient] [$inst getPlacementStatus]]
  }
  return $snapshot
}

proc pin3d_restore_2d_placement {snapshot} {
  foreach record $snapshot {
    lassign $record inst location orient status
    # setLocation refers to the oriented bounding box. Restore orientation
    # first, then the exact DBU coordinates and original placement status.
    $inst setPlacementStatus PLACED
    $inst setOrient $orient
    $inst setLocation {*}$location
    $inst setPlacementStatus $status
  }
}

proc pin3d_legalize_2d {stage {initial_limits {}}} {
  set retry_limits {300 300}
  if {[info exists ::env(ORD_2D_DPL_RETRY_MAX_DISPLACEMENT)]} {
    set retry_limits $::env(ORD_2D_DPL_RETRY_MAX_DISPLACEMENT)
  }
  pin3d_validate_2d_displacement $initial_limits initial_displacement
  pin3d_validate_2d_displacement $retry_limits ORD_2D_DPL_RETRY_MAX_DISPLACEMENT
  # Whitespace in a Tcl list must not turn an identical budget into a retry.
  set initial_limits [list {*}$initial_limits]
  set retry_limits [list {*}$retry_limits]
  set initial_args {}
  if {$initial_limits ne ""} {
    set initial_args [list -max_displacement $initial_limits]
    if {$retry_limits ne ""} {
      foreach initial $initial_limits retry $retry_limits {
        if {$retry < $initial} {
          error "ORD_2D_DPL_RETRY_MAX_DISPLACEMENT cannot reduce the initial displacement"
        }
      }
    }
  }

  # Keep the entry positions rather than treating a failed partial placement
  # as a new starting point (which would silently compound displacement).
  set snapshot [pin3d_capture_2d_placement]
  set failed [catch {log_cmd detailed_placement {*}$initial_args} message options]
  if {$failed} {
    if {![string match "*DPL-0036*" $message] ||
        $retry_limits eq "" || $retry_limits eq $initial_limits} {
      return -options $options $message
    }
    puts "INFO(OR): DPL_2D_RETRY stage=$stage initial_error=$message max_displacement_um={$retry_limits}"
    if {[catch {pin3d_restore_2d_placement $snapshot} restore_error]} {
      return -options $options "$message during $stage; cannot restore entry placement: $restore_error"
    }
    set retry_failed [catch {
      log_cmd detailed_placement -max_displacement $retry_limits
      log_cmd check_placement -verbose
    } retry_message retry_options]
    if {$retry_failed} {
      if {[catch {pin3d_restore_2d_placement $snapshot} restore_error]} {
        append retry_message "; cannot restore entry placement: $restore_error"
      }
      return -options $retry_options "$message during $stage; bounded legalization retry failed: $retry_message"
    }
    puts "INFO(OR): DPL_2D_RECOVERED stage=$stage"
    return 1
  }
  log_cmd check_placement -verbose
  return 0
}
