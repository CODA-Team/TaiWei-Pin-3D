# ASAP7-specific via and row geometry, also used on the mirrored ASAP7 die.
proc ::pin3d_pdn::asap7_clearance {tech gap minimum} {
  # PDNGEN trims M3 to the V2 enclosure at the last M2 followpin.
  # Leave room for that pad even when the wider power via is unavailable.
  set via [$tech findVia VIA23]
  if {$via eq "NULL"} { error "Missing ASAP7 VIA23 for TSV clearance" }
  set pad [$via getBBox]
  set extent [expr {max(-[$pad yMin], [$pad yMax])}]
  set m3 [$tech findLayer M3]
  set clearance [$m3 getSpacing]
  set minimum [expr {max($minimum, $clearance+$extent)}]
  # At a TSV corner the ASAP7 LEF58 rule is stricter than parallel spacing.
  set corner [odb::dbStringProperty_find $m3 LEF58_CORNERSPACING]
  if {$corner ne "NULL"} {
    foreach {match value} [regexp -all -inline -nocase {\mSPACING\s+([0-9.]+)} [$corner getValue]] {
      set clearance [expr {max($clearance, [ord::microns_to_dbu $value])}]
    }
  }
  set gap [expr {max($gap, $clearance+$extent)}]
  return [list $gap $minimum]
}

# A TSV clips M3 in Y and M6 in X. Reject sites that would leave a
# positive intersection too small for VIA56 at either end of a stripe.
# Offset and paired spacing match the bottom grid. The lateral keepout
# includes the PDNGEN spacing expansion at each TSV edge (um).
proc ::pin3d_pdn::asap7_sites {sites} {
  set block [ord::get_db_block]
  set tech [ord::get_db_tech]
  set core [$block getCoreArea]
  set pad [[$tech findVia VIA56] getBBox]
  set safe {}
  foreach layer {M3 M6} axis {X Y} level {0 1} offset {0.300 0.513} gap {0.072 0.096} \
      clearance {0.104 0.036} origin [list [$core xMin] [$core yMin]] extent [list [expr {[$pad xMax]-[$pad xMin]}] [expr {[$pad yMax]-[$pad yMin]}]] {
    lassign [mesh $layer 0.27 $level] width pitch
    set period [ord::microns_to_dbu $pitch]
    set half [expr {[ord::microns_to_dbu $width]/2}]
    set radius [ord::microns_to_dbu [expr {1.5+$clearance}]]
    set tracks [[$block findTrackGrid [$tech findLayer $layer]] getGrid$axis]
    foreach phase [list $offset [expr {$offset+$width+$gap}]] {
      set center [nearest_track $tracks [expr {$origin+[ord::microns_to_dbu $phase]}]]
      lappend checks($axis) [list $center $half $radius $period $extent]
    }
  }
  foreach site $sites {
    lassign $site net x y
    set ok 1
    foreach axis {X Y} pos [list $x $y] {
      foreach check $checks($axis) {
        lassign $check center half radius period extent
        foreach distance [list [expr {$pos-$center}] [expr {$center-$pos}]] {
          set overlap [expr {($distance+$half-$radius)%$period}]
          if {$overlap > 0 && $overlap < $extent} { set ok 0 }
        }
      }
    }
    if {$ok} { lappend safe $site }
  }
  return $safe
}

# ASAP7 M2/M3 rail taps and the M3-to-M6 internal stack. Work on PDNGEN's
# actual intersections, never on the signal wires or the routed DEF. All
# horizontal/vertical dimensions in these ASAP7 templates are nm (1 DBU).
# Use explicit DEF rectangles so the two stack orders have the same physical
# geometry. One master per template, shared by all nets and intersections.
proc ::pin3d_pdn::array_master {i suffix cols rows low_w low_h high_w high_h} {
  set block [ord::get_db_block]
  set tech [ord::get_db_tech]
  set name PG3D_V${i}${suffix}_${cols}x${rows}_${low_w}_${low_h}_${high_w}_${high_h}
  set master [$block findVia $name]
  if {$master ne "NULL"} { return $master }
  set master [odb::dbVia_create $block $name]
  set low [$tech findLayer M${i}$suffix]
  set high [$tech findLayer M[expr {$i+1}]$suffix]
  set cut [$tech findLayer V${i}$suffix]
  # Cut width/height and center pitches from the ASAP7 array rules.
  lassign [dict get {2 {18 18 36 36} 3 {18 24 52 58} 4 {24 24 58 58} 5 {24 32 58 66}} $i] cw ch px py
  foreach layer [list $low $high] w [list $low_w $high_w] h [list $low_h $high_h] {
    if {$w < ($cols-1)*$px+$cw || $h < ($rows-1)*$py+$ch} {
      error "ASAP7 pad cannot cover $name on [$layer getName]"
    }
    odb::dbBox_create $master $layer [expr {-$w/2}] [expr {-$h/2}] [expr {$w/2}] [expr {$h/2}]
  }
  for {set c 0} {$c < $cols} {incr c} {
    set x [expr {(2*$c-$cols+1)*$px/2}]
    for {set r 0} {$r < $rows} {incr r} {
      set y [expr {(2*$r-$rows+1)*$py/2}]
      odb::dbBox_create $master $cut [expr {$x-$cw/2}] [expr {$y-$ch/2}] \
        [expr {$x+$cw/2}] [expr {$y+$ch/2}]
    }
  }
  return $master
}

proc ::pin3d_pdn::replace_via {old master x y} {
  if {[odb::dbSBox_create [$old getSWire] $master $x $y [$old getWireShapeType]] eq "NULL"} {
    error "Cannot create [$master getName] at $x $y"
  }
  odb::dbSBox_destroy $old
}

# Replace only true three-level crossings. V4/V5 on SRAM straps are separate.
proc ::pin3d_pdn::fit_asap7_vias {tier taps} {
  set block [ord::get_db_block]
  set tech [ord::get_db_tech]
  if {[$tech getDbUnitsPerMicron] != 1000} { error "ASAP7 via templates require 1 nm DBU" }
  set suffix [expr {$tier eq "upper" ? "_m" : ""}]
  set xtracks [[$block findTrackGrid [$tech findLayer M5$suffix]] getGridX]
  set ytracks [[$block findTrackGrid [$tech findLayer M4$suffix]] getGridY]
  set space [[$tech findLayer M3$suffix] getSpacing]
  # Index by 1 um X bins, with an extra bin on each side for the widest
  # supported M3 stripe. A single TSV can intersect several bins.
  if {$tier eq "bottom"} {
    foreach inst $taps {
      set b [$inst getBBox]
      for {set k [expr {[$b xMin]/1000-1}]} {$k <= [$b xMax]/1000+1} {incr k} {
        lappend blocked($k) [rectangle $b]
      }
    }
  }
  foreach net {BOT_VDD BOT_VSS} {
    set stacks {}
    set fills {}
    foreach swire [[$block findNet $net] getSWires] {
      foreach box [$swire getWires] {
        if {![$box isVia]} {
          if {[$box getWireShapeType] eq "DRCFILL" &&
              [[$box getTechLayer] getName] in [list M4$suffix M5$suffix]} {
            set key [list [expr {([$box xMin]+[$box xMax])/2}] [expr {([$box yMin]+[$box yMax])/2}]]
            dict lappend fills $key $box
          }
          continue
        }
        set via [$box getBlockVia]
        if {$via eq "NULL"} { set via [$box getTechVia] }
        if {![info exists index($via)]} {
          set index($via) 0
          set layer [[$via getBottomLayer] getName]
          if {$suffix eq ""} {
            if {[regexp {^M([2-5])$} $layer -> i]} { set index($via) $i }
          } elseif {[regexp {^M([4-6])_m$} $layer -> i]} {
            set index($via) [expr {$i-1}]
          }
        }
        set i $index($via)
        if {!$i} { continue }
        lassign [$box getViaXY] x y
        if {$i != 2} {
          dict set stacks [list $x $y] $i $box
          continue
        }
        # Size the array to the local overlap (which may be clipped).
        # M3 is RECTONLY, so its pad must retain the full stripe width.
        # Keep the original tap if a taller array pad would hit a TSV.
        if {![info exists width($via)]} {
          set bbox [$via getBBox]
          set width($via) [expr {[$bbox xMax]-[$bbox xMin]}]
        }
        set w $width($via)
        set n [expr {($w-18)/36}]
        set bin [expr {$x/1000}]
        if {[info exists blocked($bin)]} {
          foreach rect $blocked($bin) {
            lassign $rect lx ly hx hy
            if {$y+14+$space <= $ly || $y-14-$space >= $hy} { continue }
            if {$x+$w/2+$space > $lx && $x-$w/2-$space < $hx} {
              set n 0
              break
            }
          }
        }
        if {$n < 1} { continue }
        if {![info exists tap($n,$w)]} {
          set tap($n,$w) [array_master 2 "" $n 1 [expr {36*$n-8}] 18 $w 28]
        }
        replace_via $box $tap($n,$w) $x $y
      }
    }
    dict for {key group} $stacks {
      if {![dict exists $group 3] || ![dict exists $group 4] || ![dict exists $group 5]} { continue }
      lassign $key x y
      set cx [nearest_track $xtracks $x]
      set cy [nearest_track $ytracks $y]
      set base [dict get $group 3]
      set cap [dict get $group 5]
      set room_x [expr {[$base xMax]-[$base xMin]-2*abs($cx-$x)}]
      set room_y [expr {[$cap yMax]-[$cap yMin]-2*abs($cy-$y)}]
      # Both M4 and M5 see legal widths (0.120 / 0.216 / 0.408).
      # Keep the top enclosure inside the end of the horizontal M6
      # stripe, even when the last M3 stripe has only one column of cuts.
      set cols [expr {$room_x >= 120 ? 2 : 1}]
      set pad [expr {$cols == 2 ? 84 : 36}]
      set h [expr {$room_y >= 408 ? 408 : ($room_y >= 216 ? 216 : 120)}]
      set rows [expr {$h == 408 ? 6 : ($h == 216 ? 3 : 1)}]
      # At a clipped stripe end, retain PDNGEN's original via AND fill
      # when the wider, track-aligned array would leave the overlap.
      if {$room_x < $pad || $room_y < $h} { continue }
      foreach i {3 4 5} {
        set lo [expr {$i == 3 ? $pad : 120}]
        set hi [expr {$i == 5 && $cols == 1 ? 36 : 120}]
        set m [array_master $i $suffix $cols $rows $lo $h $hi $h]
        replace_via [dict get $group $i] $m $cx $cy
      }
      if {[dict exists $fills $key]} {
        foreach fill [dict get $fills $key] { odb::dbSBox_destroy $fill }
      }
    }
  }
}

# Distances are in microns, TSV resistance in ohms.
return [dict create landing M6 feed M7 faces {HBM_B HBM_T} resistance 0.2338152126 \
  step 5.4 offset 3.375 snap 1 site_filter asap7_sites bottom_local M3 rail_width 0.018 use_2d_seed 1 \
  via_options {-fixed_vias M7_M6 -cut_pitch {0.078 0.078}} clearance asap7_clearance \
  bottom_fit fit_asap7_vias upper_fit fit_asap7_vias upper_local M3_m \
  bottom_stripes {{M7 feed} {HBM_B bridge}} \
  upper_stripes {{HBM_T bridge}} \
  bottom_links {{M6 M7} {M7 HBM_B}} upper_links {{HBM_T M6_m}} \
  halo 0 macro_stripes {{M5 0.12 1.08 0.1 -snap_to_grid}} \
  macro_links {{M4 M5} {M5 M6}} upper_halo {0 0.288} upper_track M6_m \
  upper_access {{M5_m VERTICAL 0.12 0.54}} upper_macro_links {{M4_m M5_m} {M5_m M6_m}}]
