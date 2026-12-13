# placement_rows.tcl
# Build rows and temporary macro halos for the active placement site.

proc _snap_down_dbu {x pitch} {
  if {$pitch <= 0} { error "ERROR: pitch must be > 0, got $pitch" }
  return [expr {($x / $pitch) * $pitch}]   ;# floor to pitch grid
}

proc _snap_up_dbu {x pitch} {
  if {$pitch <= 0} { error "ERROR: pitch must be > 0, got $pitch" }
  if {$x % $pitch == 0} { return $x }
  return [expr {(($x / $pitch) + 1) * $pitch}]  ;# ceil to pitch grid
}

proc _clamp_dbu {x lo hi} {
  if {$x < $lo} { return $lo }
  if {$x > $hi} { return $hi }
  return $x
}

# Get die area in DBU: {lx ly ux uy}
proc or_get_die_area_dbu {block} {
  lassign [ord::get_die_area] dlx_um dly_um dux_um duy_um
  return [list \
    [$block micronsToDbu $dlx_um] \
    [$block micronsToDbu $dly_um] \
    [$block micronsToDbu $dux_um] \
    [$block micronsToDbu $duy_um] \
  ]
}

# Find a dbSite by name from any library in the current db. (must find or error)
proc or_find_site_by_name_in_db {site_name} {
  set db [ord::get_db]
  foreach lib [$db getLibs] {
    set s [odb::dbLib_findSite $lib $site_name]
    if {$s ne "" && $s ne "NULL"} { return $s }
  }
  error "ERROR: cannot resolve site '$site_name' via odb::dbLib_findSite in any dbLib."
}

proc pin3d_macro_place_halo_for_tier {tier} {
  set normalized_tier [string tolower [string trim $tier]]
  switch -- $normalized_tier {
    upper { set tier_var MACRO_PLACE_HALO_UPPER }
    bottom { set tier_var MACRO_PLACE_HALO_BOTTOM }
    default { set tier_var "" }
  }

  if {$tier_var ne "" && [info exists ::env($tier_var)] && $::env($tier_var) ne ""} {
    set values $::env($tier_var)
  } elseif {[info exists ::env(MACRO_PLACE_HALO)] && $::env(MACRO_PLACE_HALO) ne ""} {
    set values $::env(MACRO_PLACE_HALO)
  } else {
    return [list 0.0 0.0]
  }

  switch -- [llength $values] {
    1 {
      set halo_x [expr {double([lindex $values 0])}]
      set halo_y $halo_x
    }
    2 {
      set halo_x [expr {double([lindex $values 0])}]
      set halo_y [expr {double([lindex $values 1])}]
    }
    default {
      if {$tier_var ne "" && [info exists ::env($tier_var)] && $::env($tier_var) ne ""} {
        error "ERROR: $tier_var must have 1 or 2 values, got '$::env($tier_var)'"
      }
      error "ERROR: MACRO_PLACE_HALO must have 1 or 2 values, got '$::env(MACRO_PLACE_HALO)'"
    }
  }

  if {$halo_x < 0.0 || $halo_y < 0.0} {
    if {$tier_var ne "" && [info exists ::env($tier_var)] && $::env($tier_var) ne ""} {
      error "ERROR: $tier_var must be >= 0, got '$::env($tier_var)'"
    }
    error "ERROR: MACRO_PLACE_HALO must be >= 0, got '$::env(MACRO_PLACE_HALO)'"
  }

  return [list $halo_x $halo_y]
}

source [file join [file dirname [info script]] placement_blockages.tcl]

proc or_rebuild_rows_for_site {new_site tier} {
  lassign [ord::get_die_area] die_lx die_ly die_ux die_uy
  lassign [pin3d_core_margins] left bottom right top
  set core_lx [expr {$die_lx + $left}]
  set core_ly [expr {$die_ly + $bottom}]
  set core_ux [expr {$die_ux - $right}]
  set core_uy [expr {$die_uy - $top}]
  if {$core_ux <= $core_lx || $core_uy <= $core_ly} {
    error "CORE_MARGIN leaves no core inside the die"
  }

  # deterministic: site must exist in dbLib
  set site [or_find_site_by_name_in_db $new_site]
  if {[$site getWidth] <= 0 || [$site getHeight] <= 0} {
    error "ERROR: invalid site '$new_site' (w=[$site getWidth] h=[$site getHeight])"
  }
  pin3d_clear_macro_halos
  if { [find_macros] != "" } {
    lassign [pin3d_macro_place_halo_for_tier $tier] halo_x halo_y
    set blockage_width [expr {max($halo_x, $halo_y)}]
    pin3d_create_macro_halos $blockage_width $tier
  }
  # make_rows will rebuild rows (and clear existing ones internally)
  make_rows -core_area [list $core_lx $core_ly $core_ux $core_uy] -site $new_site
}
