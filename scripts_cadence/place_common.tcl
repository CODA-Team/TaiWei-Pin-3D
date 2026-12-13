# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# Scope a physical tier around one Innovus pass. Save the original
# constraints and master classes before changing rows or running ECO.
# The calling stage owns its solver, options and output paths.
# ============================================================
namespace eval pc { namespace export with_placement_tier }

# Some heterogeneous libraries have no common buffer or inverter footprint.
# Innovus ignores setBufFootPrint and setInvFootPrint in automatic mode.
# Only platforms providing explicit equivalence classes enter manual mode.
proc pc::select_footprints {tier} {
  set file [_get CDS_TIER_FOOTPRINT_FILE]
  if {$file eq ""} { return }
  set key [string toupper $tier]
  set buffers [_get CDS_BUF_FOOTPRINT_$key]
  set inverters [_get CDS_INV_FOOTPRINT_$key]
  if {![file isfile $file] || $buffers eq "" || $inverters eq ""} {
    error "Incomplete buffer/inverter footprints for tier=$tier file=$file"
  }
  cds::log_cmd loadFootPrint -infile $file
  cds::log_cmd setBufFootPrint $buffers
  cds::log_cmd setInvFootPrint $inverters
}

# Save the exact incoming state. The first inactive die can be unplaced.
# Delay changes to the database until all input states have been collected.
proc pc::freeze_inactive_tier {tier} {
  set inactive [expr {$tier eq "upper" ? "bottom" : "upper"}]
  # Innovus uses enum values such as "none" for instance dontTouch.
  set statuses {}
  set inst_locks {}
  foreach inst [dbGet -e -p2 top.insts.cell.name "*_$inactive"] {
    set status [dbGet $inst.pStatus]
    if {$status ne "fixed"} { dict lappend statuses $status $inst }
    dict lappend inst_locks [dbGet $inst.dontTouch] $inst
  }

  # Use timing library objects for dont_use, including all MMMC corners.
  set usable {}
  foreach pattern [_as_list DNU_FOR_[string toupper $tier]] {
    foreach_in_collection cell [get_lib_cells $pattern] {
      if {[get_property $cell dont_use] ni {true 1}} { lappend usable [get_object_name $cell] }
    }
  }
  puts "INFO(CDS): Inactive tier $inactive statuses=[dict keys $statuses] dontTouch=[dict keys $inst_locks]"
  try {
    dict for {status insts} $statuses { dbSet $insts.pStatus fixed }
    set classes [cds_cover_tier_masters $inactive]
  } on error {message options} {
    dict for {status insts} $statuses { dbSet $insts.pStatus $status }
    return -options $options $message
  }
  return [dict create classes $classes statuses $statuses inst_locks $inst_locks \
    usable [lsort -unique $usable]]
}

proc pc::restore_inactive_tier {saved new_net_locks} {
  cds_restore_tier_masters [dict get $saved classes]
  dict for {status insts} [dict get $saved statuses] { dbSet $insts.pStatus $status }
  dict for {lock insts} [dict get $saved inst_locks] { dbSet $insts.dontTouch $lock }
  set usable [dict get $saved usable]
  if {[llength $usable]} { set_dont_use $usable false }
  _release_tier_net_locks $new_net_locks
}

# The caller chooses the physical and logical policy. Always restore the
# incoming placement, library and net restrictions, even on a Tcl error.
proc pc::with_placement_tier {tier args} {
  set body [lindex $args end]
  set policy [lrange $args 0 end-1]
  set saved [pc::freeze_inactive_tier $tier]
  set locks {}
  try {
    set locks [cds::log_cmd apply_tier_policy $tier {*}$policy]
    uplevel 1 $body
  } finally {
    pc::restore_inactive_tier $saved $locks
  }
}

# Check while the other die is fixed. The caller decides which pass must
# be legal before it can publish the checkpoint.
proc pc::check_placement {tier report} {
  set violations [cds::log_cmd checkPlace $report -noPreplaced]
  set unplaced [llength [dbGet -e -p top.insts.pStatus unplaced]]
  puts "INFO(CDS): $tier checkPlace=$violations unplaced=$unplaced report=$report"
  return [expr {$violations == 0 && $unplaced == 0}]
}

proc pc::save_image {collection path tier} {
  upvar 1 $collection images
  set image [cds_stage_image $path placement $tier]
  if {$image ne ""} { lappend images $image }
}

# Post-export bookkeeping only. Each main script writes its own files.
proc pc::finish_stage {stage target inputs outputs images {details {}}} {
  lassign $inputs def_in v_in sdc_in
  lassign $outputs def_out v_out sdc_out
  cds::require_outputs $outputs
  set stem [file rootname $def_out]
  if {[file exists $stem.odb]} { close [open $stem.odb.stale w] }
  set record [dict create def_in $def_in v_in $v_in sdc_in $sdc_in \
    def_out $def_out v_out $v_out sdc_out $sdc_out png_out [lindex $images end] images $images]
  cds_write_stage_manifest [file dirname $def_out] $stage $target [dict merge $record $details]
  puts "CDS_PLACEMENT_COMPLETE [file tail $stem]"
}

# A zero-round restart can reuse the last Init checks only for the same
# files and row settings. Missing fingerprints fall back to a physical check.
proc pc::init_check_key {files} {
  if {[catch {set sums [exec sha256sum -- {*}$files]}]} { return {} }
  set key [list $sums]
  foreach name {DESIGN_NAME UPPER_SITE BOTTOM_SITE CORE_MARGIN MACRO_PLACE_HALO
                MACRO_PLACE_HALO_UPPER MACRO_PLACE_HALO_BOTTOM} {
    lappend key [_get $name]
  }
  foreach lef [_get LEF_FILES] {
    if {![file isfile $lef]} { return {} }
    lappend key $lef [file size $lef] [file mtime $lef]
  }
  return $key
}

proc pc::init_checked {manifest files} {
  if {![file isfile $manifest]} { return 0 }
  # Parse the generated record as data. Never evaluate a previous run's Tcl.
  if {[catch {
    set fp [open $manifest r]
    try { set data [read $fp] } finally { close $fp }
    set record [lindex $data end]
    set saved [dict get $record legal_inputs]
  }]} { return 0 }
  return [expr {$saved ne "" && $saved eq [pc::init_check_key $files]}]
}

# Legacy or modified Init checkpoint. Rebuild each die's physical view for
# checkPlace only. No optimizer, repair, or additional net masks are needed.
proc pc::check_initial_placement {reports} {
  foreach tier {upper bottom} {
    pc::with_placement_tier $tier -fixlib 0 -notouch 0 -allow_net all {
      cds::log_cmd rebuild_rows_for_site $::env(PLACE_SITE) $tier
      pmu::reset_tier_halos $tier
      set report [file join $reports 3_place_init_check_$tier.rpt]
      if {![pc::check_placement $tier $report]} {
        error "Cannot publish 3_legalize. See $report"
      }
    }
  }
}
