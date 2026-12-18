# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ==========================================
# place_macro_util.tcl
# Common helpers for die-by-die macro placement.
# The tier visibility and overlap behavior are defined by LEF views.
# This file does not create extra blockages for the opposite tier.
# ==========================================

namespace eval pmu {}

proc pmu::is_macro_like_inst {inst_ptr} {
  if {$inst_ptr eq "" || $inst_ptr eq "0x0"} {
    return 0
  }

  set sub_class [string tolower [dbGet $inst_ptr.cell.subClass]]
  set base_class [string tolower [dbGet $inst_ptr.cell.baseClass]]
  if {[string match "*block*" $sub_class] || [string match "*block*" $base_class]} {
    return 1
  }
  if {[string match "*ring*" $sub_class] || [string match "*ring*" $base_class]} {
    return 1
  }
  set site_name [dbGet $inst_ptr.cell.site.name]
  if {$site_name eq "" || $site_name eq "0x0"} {
    return 1
  }
  return 0
}

# A single value applies to both axes. An explicit tier value wins.
proc pmu::_get_halos {{tier ""}} {
  set key MACRO_PLACE_HALO_[string toupper [string trim $tier]]
  if {$key ni {MACRO_PLACE_HALO_UPPER MACRO_PLACE_HALO_BOTTOM} ||
      ![info exists ::env($key)] || $::env($key) eq ""} {
    set key MACRO_PLACE_HALO
  }
  if {![info exists ::env($key)] || $::env($key) eq ""} { return {0 0} }
  set values $::env($key)
  switch -- [llength $values] {
    1 { return [lrepeat 2 [lindex $values 0]] }
    2 { return $values }
    default { error "$key must have 1 or 2 values, got '$values'" }
  }
}

proc pmu::_norm_tier {tier} {
  set t [string tolower $tier]
  if {$t ne "upper" && $t ne "bottom"} {
    error "pmu::_norm_tier: tier must be upper or bottom, got '$tier'"
  }
  return $t
}

proc pmu::get_tier_macro_cells {tier} {
  set t [pmu::_norm_tier $tier]
  set pat "*_${t}"
  set cells {}

  foreach inst [dbGet -p2 top.insts.cell.name $pat] {
    if {[pmu::is_macro_like_inst $inst]} {
      lappend cells [dbGet $inst.cell.name]
    }
  }

  return [lsort -unique $cells]
}

proc pmu::get_tier_macro_insts {tier} {
  set t [pmu::_norm_tier $tier]
  set pat "*_${t}"
  set insts {}
  foreach inst [dbGet -p2 top.insts.cell.name $pat] {
    if {[pmu::is_macro_like_inst $inst]} {
      lappend insts $inst
    }
  }
  return $insts
}

# Discard halos inherited from the previous tier. Only active macro masters
# need spacing in this view. Return the same margins for concurrent placement.
proc pmu::reset_tier_halos {tier} {
  lassign [pmu::_get_halos $tier] halo_x halo_y
  cds::log_cmd deleteHaloFromBlock -allBlock
  foreach cell [pmu::get_tier_macro_cells $tier] {
    cds::log_cmd addHaloToBlock -cell $cell $halo_x $halo_y $halo_x $halo_y
  }
  return [list $halo_x $halo_y]
}

# Concurrent macro placement also seeds movable cells on both tiers. These
# are not legalized yet, but defIn requires manufacturing-grid coordinates.
# Use integer DBU; never move fixed macros or assign a location to an unplaced cell.
proc pmu::snap_placed_to_mfg_grid {} {
  set grid [dbGet -d head.mfgGrid]
  if {![string is integer -strict $grid] || $grid < 1} {
    error "Invalid manufacturing grid in DBU: $grid"
  }
  if {$grid == 1} { return }
  set moved 0
  foreach inst [dbGet -e -p top.insts.pStatus placed] {
    lassign [lindex [dbGet -d $inst.pt] 0] x y
    if {$x % $grid == 0 && $y % $grid == 0} { continue }
    set nx [expr {round(double($x) / $grid) * $grid}]
    set ny [expr {round(double($y) / $grid) * $grid}]
    dbSet -d $inst.pt [list $nx $ny]
    if {[lindex [dbGet -d $inst.pt] 0] ne [list $nx $ny]} {
      error "Failed to align [dbGet $inst.name] to the manufacturing grid"
    }
    incr moved
  }
  puts "INFO(PMU): manufacturing grid=$grid DBU, snapped $moved placed instances"
}

proc pmu::set_tier_macro_status {tier status} {
  set insts [pmu::get_tier_macro_insts $tier]
  if {![llength $insts]} {
    puts "INFO(PMU): No ${tier} macros found."
    return
  }
  dbSet $insts.pStatus $status
  puts "INFO(PMU): Set [llength $insts] ${tier} macros to '$status'."
}

proc pmu::set_all_tier_macros_fixed {} {
  pmu::set_tier_macro_status upper fixed
  pmu::set_tier_macro_status bottom fixed
}
