# Placement options and scoped tier-local DPL for the OpenROAD stages.
source $::env(OPENROAD_SCRIPTS_DIR)/tier_view.tcl

# Optional displacement in microns, then the shared fallback, then DPL's
# native default. Return options so each stage can show its native command.
proc pin3d_detailed_placement_args {{limits {}}} {
  set args {}
  if {$limits eq "" && [info exists ::env(PIN3D_DPL_MAX_DISPLACEMENT)]} {
    set limits $::env(PIN3D_DPL_MAX_DISPLACEMENT)
  }
  if {$limits ne ""} {
    if {[llength $limits] != 2} {
      error "PIN3D_DPL_MAX_DISPLACEMENT requires two distances in microns: {x y}"
    }
    foreach limit $limits {
      if {![string is integer -strict $limit] || $limit <= 0} {
        error "PIN3D_DPL_MAX_DISPLACEMENT distances must be positive integers in microns"
      }
    }
    set args [list -max_displacement $limits]
  }
  return $args
}

proc pin3d_detailed_placement {{limits {}}} {
  log_cmd detailed_placement {*}[pin3d_detailed_placement_args $limits]
}

# Tier-local DPL on rows already prepared by the active tier's policy.
# The full master view is restored before returning to GRT, including on
# failure. When possible, save a diagnostic checkpoint of that restored view.
proc pin3d_detailed_placement_for_tier {tier {limits {}}} {
  set status [catch {
    pin3d_with_tier_view $tier {
      pin3d_detailed_placement $limits
    }
  } message options]
  if {$status != 0} {
    if {[info exists ::env(RESULTS_DIR)] && $::env(RESULTS_DIR) ne ""} {
      set prefix route_dpl_failed
      if {[info exists ::stage_name]} { set prefix "${::stage_name}_dpl_failed" }
      if {[catch {
        write_db [file join $::env(RESULTS_DIR) "${prefix}.odb"]
        write_sdc -no_timestamp [file join $::env(RESULTS_DIR) "${prefix}.sdc"]
      } snapshot_error]} {
        puts "WARNING: failed to save DPL checkpoint: $snapshot_error"
      }
    }
    return -options $options $message
  }
}
