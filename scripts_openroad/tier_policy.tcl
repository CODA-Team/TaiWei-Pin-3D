# tier_policy.tcl
# Select libraries, site, tie cells, optional netlist masks and rows for one tier.

source [file join [file dirname [info script]] .. platforms common pdn pdn_core.tcl]

# Match the library patterns in the platform configuration.
proc _as_list {name} {
  if {[info exists ::env($name)]} { return $::env($name) }
  return {}
}

proc _expand_libcells {patterns} {
  set cells {}
  foreach pattern $patterns {
    if {[catch {set hits [get_lib_cells $pattern]}]} { continue }
    foreach hit $hits { lappend cells [::sta::LibertyCell_name $hit] }
  }
  return [lsort -unique $cells]
}

proc _set_dont_use {cells} {
  foreach cell $cells { set_dont_use $cell }
}

# A full 3D optimization stage may switch between upper and bottom inside one
# OpenROAD process. Clear the previous tier's library mask before installing
# the next one; otherwise the second repair pass has no legal tier cell left.
proc _unset_dont_use {cells} {
  if {![llength $cells]} { return }
  if {![llength [info commands unset_dont_use]]} {
    error "OpenROAD does not provide unset_dont_use; cannot switch tier repair libraries safely"
  }
  foreach c $cells {
    unset_dont_use $c
  }
}

proc _configure_tier_dont_use {tier dnu_up dnu_bottom} {
  set tier [string tolower $tier]
  if {$tier ni {upper bottom}} {
    error "_configure_tier_dont_use: tier must be upper or bottom"
  }

  _unset_dont_use [lsort -unique [concat $dnu_up $dnu_bottom]]
  if {$tier eq "upper"} {
    _set_dont_use $dnu_up
  } else {
    _set_dont_use $dnu_bottom
  }
}

# ------------------------------------------------------------
# Apply tier policy: select site, rows, tie cells and optimization policy.
# Options (defaults):
#   -fixlib 0: enable tier-specific dont_use library filtering when set to 1.
#   -allow_net all: resolved net class supplied by the caller. This procedure
#     never overrides it from the environment.
#   -netlist_mask 1: update net/cell locks; 0 leaves existing flags unchanged.
#   -rebuild_rows 1: rebuild rows for the selected tier's placement site.
#   -skip_clock_nets 0: unlock identified clocks instead of class-locking them.
#   -inactive_cell_mask 1: protect ordinary cells on the other die;
#     0 releases the ordinary tier cell mask. PIN3D_INACTIVE_TIER_DONT_TOUCH
#     can disable these ordinary cell-mask updates.
#   -quiet 0: suppress policy detail logs when set to 1.
# ------------------------------------------------------------
proc apply_tier_policy {tier args} {
  set tier [string tolower $tier]
  if {$tier ne "upper" && $tier ne "bottom"} {
    error "apply_tier_policy: tier must be 'upper' or 'bottom'"
  }

  array set opt {
    -quiet    0
    -fixlib   0
    -allow_net all
    -netlist_mask 1
    -rebuild_rows 1
    -skip_clock_nets 0
    -inactive_cell_mask 1
  }
  if {([llength $args] % 2) != 0} {
    error "apply_tier_policy: args must be key-value pairs, got: $args"
  }
  foreach {k v} $args {
    if {![info exists opt($k)]} { error "apply_tier_policy: unknown option $k" }
    set opt($k) $v
  }

  set dnu_up  [_as_list DNU_FOR_UPPER]
  set dnu_bot [_as_list DNU_FOR_BOTTOM]
  if {$opt(-netlist_mask)} {
    set effective_allow_net [_normalize_allow_net_class $opt(-allow_net)]
  }
  set total_start_ms [clock milliseconds]
  set fixlib_start_ms $total_start_ms

  if {$opt(-fixlib)} {
    _configure_tier_dont_use $tier [_expand_libcells $dnu_up] [_expand_libcells $dnu_bot]
  }

  if {$tier eq "upper"} {
    set ::env(TIEHI_CELL_AND_PORT) $::env(UPPER_TIEHI_CELL_AND_PORT)
    set ::env(TIELO_CELL_AND_PORT) $::env(UPPER_TIELO_CELL_AND_PORT)
    if {[info exists ::env(UPPER_SITE)]} { set ::env(PLACE_SITE) $::env(UPPER_SITE) }

    if {!$opt(-quiet)} {
      puts "INFO(OR): Tier=UPPER applied."
    }
  } else {
    set ::env(TIEHI_CELL_AND_PORT) $::env(BOTTOM_TIEHI_CELL_AND_PORT)
    set ::env(TIELO_CELL_AND_PORT) $::env(BOTTOM_TIELO_CELL_AND_PORT)
    if {[info exists ::env(BOTTOM_SITE)]} { set ::env(PLACE_SITE) $::env(BOTTOM_SITE) }

    if {!$opt(-quiet)} {
      puts "INFO(OR): Tier=BOTTOM applied."
    }
  }

  if {[info exists ::env(DONT_USE_CELLS)] && $::env(DONT_USE_CELLS) ne ""} {
    _set_dont_use [_expand_libcells $::env(DONT_USE_CELLS)]
    if {!$opt(-quiet)} { puts "INFO(OR): Applied DONT_USE_CELLS = '$::env(DONT_USE_CELLS)'." }
  }
  set fixlib_elapsed_ms [_pin3d_elapsed_ms $fixlib_start_ms]

  set netmask_elapsed_ms 0
  if {$opt(-netlist_mask)} {
    set netmask_start_ms [clock milliseconds]
    set cell_policy [expr {$opt(-inactive_cell_mask) ? $tier : "release"}]
    pin3d_apply_netlist_masks $effective_allow_net $cell_policy \
      -quiet $opt(-quiet) -skip_clock_nets $opt(-skip_clock_nets)
    set netmask_elapsed_ms [_pin3d_elapsed_ms $netmask_start_ms]
  }
  set rebuild_elapsed_ms 0
  if {$opt(-rebuild_rows)} {
    set rebuild_start_ms [clock milliseconds]
    pin3d_pdn::rebuild_rows $::env(PLACE_SITE) $tier
    set rebuild_elapsed_ms [_pin3d_elapsed_ms $rebuild_start_ms]
  }
  if {!$opt(-quiet)} {
    puts "INFO(OR): apply_tier_policy/$tier timing fixlib_ms=$fixlib_elapsed_ms netmask_ms=$netmask_elapsed_ms rebuild_rows_ms=$rebuild_elapsed_ms total_ms=[_pin3d_elapsed_ms $total_start_ms]"
  }
  set ::pin3d_active_placement_tier $tier
}
