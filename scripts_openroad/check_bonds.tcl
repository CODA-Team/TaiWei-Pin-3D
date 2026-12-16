# Physical checks for the square hybrid bond cuts in the TaiWei LEFs.
# Work in DEF DBU. Index by pitch so each cut visits only adjacent buckets.
proc pin3d_check_bond {x y die width gap buckets_var} {
  upvar 1 $buckets_var buckets
  lassign $die xlo ylo xhi yhi
  if {$x < $xlo || $y < $ylo || $x + $width > $xhi || $y + $width > $yhi} {
    error "Hybrid bond outside DIEAREA at ($x,$y)"
  }
  set pitch [expr {$width + $gap}]
  set i [expr {$x / $pitch}]
  set j [expr {$y / $pitch}]
  foreach a [list [expr {$i-1}] $i [expr {$i+1}]] {
    foreach b [list [expr {$j-1}] $j [expr {$j+1}]] {
      if {![info exists buckets($a,$b)]} { continue }
      foreach {px py} $buckets($a,$b) {
        set dx [expr {max(0, abs($x-$px) - $width)}]
        set dy [expr {max(0, abs($y-$py) - $width)}]
        if {$dx*$dx + $dy*$dy < $gap*$gap} {
          error "Hybrid bond spacing violation at ($x,$y) and ($px,$py)"
        }
      }
    }
  }
  lappend buckets($i,$j) $x $y
}

proc pin3d_check_routed_bonds {} {
  set block [ord::get_db_block]
  set layer [[ord::get_db_tech] findLayer $::env(HB_CUT_LAYER)]
  if {$layer eq "NULL"} { error "No hybrid bond cut layer $::env(HB_CUT_LAYER)" }
  set width [$layer getWidth]
  set gap [$layer getSpacing]
  if {$width <= 0 || $gap <= 0} { error "Missing hybrid bond width or cut spacing in LEF" }
  set box [$block getDieArea]
  set die [list [$box xMin] [$box yMin] [$box xMax] [$box yMax]]
  set decoder [odb::dbWireDecoder]
  set cuts 0
  set crossings 0
  foreach net [$block getNets] {
    set placed {}
    foreach swire [$net getSWires] {
      foreach box [$swire getWires] {
        if {![$box isVia]} { continue }
        set via [$box getTechVia]
        if {$via eq "NULL"} { set via [$box getBlockVia] }
        if {[_is_hb_via $via $::env(HB_CUT_LAYER) cache]} {
          lappend placed $via [$box getViaXY]
        }
      }
    }
    set wire [$net getWire]
    if {$wire ne "NULL"} {
      $decoder begin $wire
      while {1} {
        set op [$decoder next]
        if {$op == $odb::dbWireDecoder_END_DECODE} { break }
        if {$op == $odb::dbWireDecoder_TECH_VIA} {
          set via [$decoder getTechVia]
        } elseif {$op == $odb::dbWireDecoder_VIA} {
          set via [$decoder getVia]
        } else { continue }
        if {[_is_hb_via $via $::env(HB_CUT_LAYER) cache]} {
          lappend placed $via [$decoder getPoint]
        }
      }
    }
    if {[$net getSigType] ni {POWER GROUND}} {
      lassign [tier_net_structural_presence_detail_counts $net] upper bottom
      if {$upper && $bottom} {
        if {![llength $placed]} { error "Missing hybrid bond on [$net getName]" }
        incr crossings
      }
    }
    foreach {via origin} $placed {
      lassign $origin x y
      foreach cut [$via getBoxes] {
        if {[$cut getTechLayer] ne $layer} { continue }
        if {[$cut xMax]-[$cut xMin] != $width || [$cut yMax]-[$cut yMin] != $width} {
          error "Unsupported hybrid bond cut size on [$net getName]"
        }
        pin3d_check_bond [expr {$x + [$cut xMin]}] [expr {$y + [$cut yMin]}] $die $width $gap buckets
        incr cuts
      }
    }
  }
  puts "HANDOFF_BONDS $crossings $cuts"
}
