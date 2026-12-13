# Row construction owns only the temporary soft halos it creates.
# Existing DEF/ODB blockages, including user soft blockages, belong to the design.
proc pin3d_create_macro_halos { channel_width_in_microns tier } {
  set tech [ord::get_db_tech]
  set units [$tech getDbUnitsPerMicron]
  set block [ord::get_db_block]

  #
  # Collect up all the macros
  #
  set shapes {}
  foreach inst [$block getInsts] {
    if { [[$inst getMaster] getType] == "BLOCK" && [$inst getPlacementStatus] in {FIRM LOCKED} } {
      set mname [[$inst getMaster] getName]
      set instname [$inst getName]
      if {[string match -nocase "*_${tier}" $mname]} {
        puts "Add halo around $instname"
        set box [$inst getBBox]
        lappend shapes [odb::newSetFromRect [$box xMin] [$box yMin] [$box xMax] [$box yMax]]
      }
    }
  }

  #
  # Resize to fill the channels and edge gap
  #
  if {![llength $shapes]} { return }
  set resize_by [expr round($channel_width_in_microns * $units)]
  set shapeSet [odb::orSets $shapes]
  set shapeSet [odb::bloatSet $shapeSet $resize_by]

  #
  # Clip result to the core area
  #
  set core [$block getCoreArea]
  set xl [$core xMin]
  set yl [$core yMin]
  set xh [$core xMax]
  set yh [$core yMax]
  set core_rect [odb::newSetFromRect $xl $yl $xh $yh]
  set shapeSet [odb::andSet $shapeSet $core_rect]

  #
  # Output the blockages
  #
  set rects [odb::getRectangles $shapeSet]
  puts "Placement halo: tier=$tier width_um=$channel_width_in_microns macros=[llength $shapes] soft_rectangles=[llength $rects]"
  foreach rect $rects {
    set b [odb::dbBlockage_create $block \
      [$rect xMin] [$rect yMin] [$rect xMax] [$rect yMax]]
    $b setSoft
    dict set ::pin3d_halo_ids [$b getId] 1
  }
}

# Remove our previous tier's halos on every row rebuild and before export.
# An ODB identifier is valid only within this stage's in-memory block.
proc pin3d_clear_macro_halos {} {
  if {![info exists ::pin3d_halo_ids]} { return }
  foreach blockage [[ord::get_db_block] getBlockages] {
    if {[dict exists $::pin3d_halo_ids [$blockage getId]]} {
      odb::dbBlockage_destroy $blockage
    }
  }
  unset ::pin3d_halo_ids
}

# Placement blockages are independent of master type. COVER alone cannot
# hide an imported COMPONENT blockage. Keep global and die-outline constraints.
proc pin3d_enter_placement_view {inactive} {
  set block [ord::get_db_block]
  set keep {}
  set hidden {}
  foreach b [$block getBlockages] {
    set inst [$b getInstance]
    if {$inst ne "NULL" && ![$b isSystemReserved]
        && [pin3d_master_on_tier [$inst getMaster] $inactive]} {
      set box [$b getBBox]
      lappend hidden [list $inst [$box xMin] [$box yMin] [$box xMax] [$box yMax] \
        [$b isSoft] [$b isPushedDown] [$b getMaxDensity]]
      odb::dbBlockage_destroy $b
    } else {
      dict set keep [$b getId] 1
    }
  }
  return [list $keep $hidden]
}

# RTLMP emits soft COMPONENT halos. Other placement commands can create
# anonymous rectangles. Both kinds belong to this pass only. Rebuild the
# next tier's halos from its own fixed macros when its rows are created.
proc pin3d_leave_placement_view {tier state} {
  lassign $state keep hidden
  set block [ord::get_db_block]
  set removed 0
  foreach b [$block getBlockages] {
    set id [$b getId]
    if {[dict exists $keep $id] || [$b isSystemReserved]} { continue }
    if {[info exists ::pin3d_halo_ids]} { dict unset ::pin3d_halo_ids $id }
    odb::dbBlockage_destroy $b
    incr removed
  }
  foreach shape $hidden {
    lassign $shape inst x1 y1 x2 y2 soft pushed density
    set b [odb::dbBlockage_create $block $x1 $y1 $x2 $y2 $inst]
    if {$soft} { $b setSoft }
    if {$pushed} { $b setPushedDown }
    $b setMaxDensity $density
  }
  puts "INFO(OR): placement blockages tier=$tier cleared=$removed restored=[llength $hidden]"
}
