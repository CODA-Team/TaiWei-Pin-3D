# Export the currently loaded tier directly, before changing macro locations.
proc pin3d_mage_csv {stream values} {
  set fields {}
  foreach value $values {
    lappend fields "\"[string map [list \" \"\"] $value]\""
  }
  puts $stream [join $fields ,]
}

proc pin3d_mage_json_string {value} {
  return "\"[string map [list \\ \\\\ \" \\\" \n \\n \r \\r \t \\t] $value]\""
}

proc pin3d_mage_box {box dbu} {
  return [list [expr {double([$box xMin])/$dbu}] [expr {double([$box yMin])/$dbu}] \
    [expr {double([$box xMax])/$dbu}] [expr {double([$box yMax])/$dbu}]]
}

proc pin3d_mage_export {directory design tier} {
  file mkdir $directory
  set block [ord::get_db_block]
  set dbu [$block getDbUnitsPerMicron]
  set active [dict create]
  set macros [dict create]
  set masters [dict create]
  foreach inst [$block getInsts] {
    set master [$inst getMaster]
    set name [$master getName]
    if {[regexp {_(upper|bottom)$} $name -> owner] && $owner ne $tier} {continue}
    dict set active [$inst getName] $inst
    dict set masters $name $master
    if {[$master getType] eq "BLOCK"} {dict set macros [$inst getName] $inst}
  }
  set streams [dict create]
  try {
    foreach {suffix header} {
      floorplan {Type llx lly urx ury width height}
      macro {Name Master X Y Width Height Orient}
      stdcell {Name Master X Y Width Height Orient}
      inst {Name X Y}
      master {Master Width Height}
      master_pin {Master Pin X Y}
      io {Name X Y}
      net {}
      fixed_anchors {Name X Y}
    } {
      set filename "${design}_${suffix}.csv"
      if {$suffix eq "fixed_anchors"} {set filename fixed_anchors.csv}
      set stream [open [file join $directory $filename] w]
      fconfigure $stream -encoding utf-8 -translation lf
      dict set streams $suffix $stream
      if {$header ne {}} {pin3d_mage_csv $stream $header}
    }
    foreach {label box} [list die [$block getDieArea] core [$block getCoreArea]] {
      lassign [pin3d_mage_box $box $dbu] x1 y1 x2 y2
      pin3d_mage_csv [dict get $streams floorplan] \
        [list $label $x1 $y1 $x2 $y2 [expr {$x2-$x1}] [expr {$y2-$y1}]]
    }
    dict for {name inst} $active {
      set master [$inst getMaster]
      lassign [pin3d_mage_box [$inst getBBox] $dbu] x y x2 y2
      pin3d_mage_csv [dict get $streams inst] [list $name $x $y]
      set kind stdcell
      if {[dict exists $macros $name]} {set kind macro}
      pin3d_mage_csv [dict get $streams $kind] [list $name [$master getName] $x $y \
        [expr {double([$master getWidth])/$dbu}] \
        [expr {double([$master getHeight])/$dbu}] [$inst getOrient]]
    }
    set orientations {}
    dict for {name master} $masters {
      pin3d_mage_csv [dict get $streams master] [list $name \
        [expr {double([$master getWidth])/$dbu}] [expr {double([$master getHeight])/$dbu}]]
      set allowed [list [pin3d_mage_json_string R0]]
      if {[$master getSymmetryX]} {lappend allowed [pin3d_mage_json_string MX]}
      if {[$master getSymmetryY]} {lappend allowed [pin3d_mage_json_string MY]}
      if {[$master getSymmetryX] && [$master getSymmetryY]} {
        lappend allowed [pin3d_mage_json_string R180]
      }
      lappend orientations "[pin3d_mage_json_string $name]:\[[join $allowed ,]\]"
      foreach term [$master getMTerms] {
        if {[$term getSigType] in {POWER GROUND}} {continue}
        set coords {}
        foreach pin [$term getMPins] {
          foreach shape [$pin getGeometry] {
            if {[$shape isVia]} {continue}
            lappend coords [pin3d_mage_box $shape $dbu]
          }
        }
        if {$coords eq {}} {continue}
        set xs {}; set ys {}
        foreach box $coords {
          lassign $box x1 y1 x2 y2
          lappend xs $x1 $x2
          lappend ys $y1 $y2
        }
        set xs [lsort -real $xs]; set ys [lsort -real $ys]
        pin3d_mage_csv [dict get $streams master_pin] [list $name [$term getName] \
          [expr {([lindex $xs 0]+[lindex $xs end])/2}] \
          [expr {([lindex $ys 0]+[lindex $ys end])/2}]]
      }
    }
    set terminals [dict create]
    foreach term [$block getBTerms] {
      dict set terminals [$term getName] 1
      if {[$term getSigType] in {POWER GROUND}} {continue}
      set xs {}; set ys {}
      foreach pin [$term getBPins] {
        foreach box [$pin getBoxes] {
          lassign [pin3d_mage_box $box $dbu] x1 y1 x2 y2
          lappend xs $x1 $x2
          lappend ys $y1 $y2
        }
      }
      if {$xs eq {}} {continue}
      set xs [lsort -real $xs]; set ys [lsort -real $ys]
      pin3d_mage_csv [dict get $streams io] [list [$term getName] \
        [expr {([lindex $xs 0]+[lindex $xs end])/2}] \
        [expr {([lindex $ys 0]+[lindex $ys end])/2}]]
    }
    set anchor_count 0
    foreach net [$block getNets] {
      if {[$net getSigType] in {POWER GROUND}} {continue}
      set connections {}; set sx 0.0; set sy 0.0; set count 0
      foreach term [$net getITerms] {
        set inst [$term getInst]
        if {[dict exists $active [$inst getName]]} {
          lappend connections "[$inst getName] [[$term getMTerm] getName]"
        } else {
          lassign [pin3d_mage_box [$inst getBBox] $dbu] x1 y1 x2 y2
          set sx [expr {$sx+($x1+$x2)/2}]
          set sy [expr {$sy+($y1+$y2)/2}]
          incr count
        }
      }
      foreach term [$net getBTerms] {lappend connections "[$term getName] _IO_"}
      if {$count && $connections ne {}} {
        set name "__MAGE_CROSS_TIER_$anchor_count"
        while {[dict exists $active $name] || [dict exists $terminals $name]} {
          incr anchor_count
          set name "__MAGE_CROSS_TIER_$anchor_count"
        }
        incr anchor_count
        set point [list $name [expr {$sx/$count}] [expr {$sy/$count}]]
        pin3d_mage_csv [dict get $streams inst] $point
        pin3d_mage_csv [dict get $streams fixed_anchors] $point
        lappend connections "$name __MAGE_FIXED_ANCHOR__"
      }
      if {[llength $connections] > 1} {
        pin3d_mage_csv [dict get $streams net] [linsert $connections 0 [$net getName]]
      }
    }
  } finally {
    dict for {suffix stream} $streams {close $stream}
  }
  set rows [$block getRows]
  if {$rows eq {}} {error "MAGE input has no placement rows"}
  set site [[lindex $rows 0] getSite]
  set core [pin3d_mage_box [$block getCoreArea] $dbu]
  set metadata [open [file join $directory openroad_metadata.json] w]
  fconfigure $metadata -encoding utf-8 -translation lf
  try {
    puts $metadata "\{\"design\":[pin3d_mage_json_string $design],\"tier\":[pin3d_mage_json_string $tier],"
    puts $metadata "\"dbu_per_micron\":$dbu,\"coordinate_scale\":1,\"coordinate_units\":\"microns\","
    puts $metadata "\"core_um\":\[[join $core ,]\],\"site_um\":\[[expr {double([$site getWidth])/$dbu}],[expr {double([$site getHeight])/$dbu}]\],"
    puts $metadata "\"active_macros\":[dict size $macros],\"allowed_orientations\":\{[join $orientations ,]\},"
    puts $metadata "\"fixed_anchor_representation\":\"nonphysical_fixed_instance_terminals\"\}"
  } finally {close $metadata}
  return [dict size $macros]
}
