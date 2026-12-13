# Runtime physical views for a database loaded with the full 3D LEFs.
# Keep the complete design in memory and publish checkpoints only after
# restoring the original master types.

source [file join [file dirname [info script]] placement_blockages.tcl]

proc pin3d_master_on_tier {master tier} {
  set name [$master getName]
  expr {[string match -nocase "*_${tier}" $name]
        || ($tier eq "bottom" && [string match -nocase "*_lower" $name])}
}

# Expose one physical tier to a 2D OpenROAD command. Inactive masters
# retain their geometry and connectivity, but are temporarily classified as
# COVER. Always restore the original master types, including on failure.
proc pin3d_with_tier_view {tier body} {
  if {$tier ni {upper bottom}} {
    error "pin3d_with_tier_view requires upper or bottom"
  }
  set inactive [expr {$tier eq "bottom" ? "upper" : "bottom"}]
  set previous {}
  set blockages [pin3d_enter_placement_view $inactive]
  try {
    foreach lib [[ord::get_db] getLibs] {
      foreach master [$lib getMasters] {
        if {[pin3d_master_on_tier $master $inactive] && [$master getType] ne "COVER"} {
          lappend previous [list $master [$master getType]]
          $master setType COVER
        }
      }
    }
    puts "INFO(OR): tier view active_tier=$tier inactive_masters=[llength $previous]"
    uplevel 1 $body
  } finally {
    foreach item $previous {
      lassign $item master original_type
      $master setType $original_type
    }
    pin3d_leave_placement_view $tier $blockages
  }
}
