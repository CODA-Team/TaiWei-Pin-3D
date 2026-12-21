# Run tier-local DPL. Shared displacement arguments live in util.tcl.
source $::env(OPENROAD_SCRIPTS_DIR)/tier_view.tcl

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
