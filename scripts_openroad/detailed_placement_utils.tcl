# Optional displacement budget in microns. An unset value preserves OpenROAD's
# default; callers must propagate failure rather than exporting illegal cells.
proc pin3d_detailed_placement {{limits {}}} {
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
  log_cmd detailed_placement {*}$args
}

# Routing sees both tiers as physical geometry. DPL is a 2D engine, so expose
# only the active tier during its call, then restore all library types for GRT.
proc pin3d_detailed_placement_for_tier {tier {limits {}}} {
  if {$tier ni {upper bottom}} {
    error "pin3d_detailed_placement_for_tier requires upper or bottom"
  }
  set inactive [expr {$tier eq "bottom" ? "upper" : "bottom"}]
  set previous {}
  set status [catch {
    try {
      foreach lib [[ord::get_db] getLibs] {
        foreach master [$lib getMasters] {
          set name [$master getName]
          set other [expr {[string match -nocase "*_${inactive}" $name]
                           || ($inactive eq "bottom" && [string match -nocase "*_lower" $name])}]
          if {$other && [$master getType] ne "COVER"} {
            lappend previous [list $master [$master getType]]
            $master setType COVER
          }
        }
      }
      puts "INFO(OR): detailed placement active_tier=$tier inactive_masters=[llength $previous]"
      pin3d_detailed_placement $limits
    } finally {
      foreach item $previous {
        lassign $item master original_type
        $master setType $original_type
      }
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
