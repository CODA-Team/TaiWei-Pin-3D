proc block_channels { channel_width_in_microns tier } {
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
  }
}

proc clear_channels {} {
  set block [ord::get_db_block]

  # Collect all blockages in the current block first
  set blockages {}
  foreach blockage [$block getBlockages] {
    lappend blockages $blockage
  }

  # Destroy all collected blockages
  foreach blockage $blockages {
    odb::dbBlockage_destroy $blockage
  }
}