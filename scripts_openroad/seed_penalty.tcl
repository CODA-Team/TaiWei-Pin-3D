# Use only active standard-cell demand. Fixed shapes reduce capacity.
# These seed statistics precede GPL's first coordinate update. They do not
# model pin-density inflation, site snapping or partial-capacity blockages.
namespace eval ::relative_gp {
  # S is excess above the placement target after area-conserving smoothing.
  # H is raw excess above physical capacity. A coarse grid can hide H.
  proc penalty_from_excess {soft hard} {
    foreach value [list $soft $hard] {
      if {![string is double -strict $value] || !($value >= 0 && $value <= 1)} {
        error "Invalid excess fraction: $value"
      }
    }
    return [expr {max(0.05, min(0.50, $soft * ($soft + $hard) / 2.0))}]
  }

  # A dense tier has little slack for fast expansion. Keep its growth close
  # to GPL's 1.05 default. Sparse tiers can recover a weak initial force faster.
  proc growth_limit {penalty headroom} {
    if {![string is double -strict $penalty] || !($penalty > 0 && $penalty < Inf)} {
      error "Initial density penalty must be positive and finite"
    }
    if {![string is double -strict $headroom] || !($headroom >= 0 && $headroom <= 1)} {
      error "Invalid density headroom: $headroom"
    }
    # Aim for unit scale after 12 ideal growth steps, subject to the cap.
    # GPL modulates the actual update with the change in wirelength.
    return [expr {max(1.05, min(1.05 + 0.15*$headroom, pow(1.0/$penalty, 1.0/12.0)))}]
  }

  proc headroom {core blocked area density} {
    lassign $core l b r t
    set free [expr {double($r-$l)*($t-$b)}]
    # The caller supplies disjoint rectangles. Clip halos to the core.
    foreach bb $blocked {
      lassign $bb x0 y0 x1 y1
      set w [expr {max(0, min($x1,$r)-max($x0,$l))}]
      set h [expr {max(0, min($y1,$t)-max($y0,$b))}]
      set free [expr {$free-double($w)*$h}]
    }
    if {$density <= 0 || $free <= 0} { error "No placeable target capacity" }
    return [expr {max(0.0, 1.0-$area/($free*$density))}]
  }

  proc grid {width height count area density override} {
    if {$override ne ""} {
      return [list $override $override]
    }
    set ideal [expr {double($width)*$height*$density*$count/$area}]
    set aspect [expr {max($width,$height)/double(min($width,$height))}]
    set ratio 1
    while {2*$ratio <= $aspect} {set ratio [expr {2*$ratio}]}
    set n 2
    while {$n<1024 && 4*$n*$n*$ratio <= $ideal} {set n [expr {2*$n}]}
    set m [expr {$n*$ratio}]
    if {$width>$height} { return [list $m $n] }
    return [list $n $m]
  }

  # Rasterize in local core coordinates. A fractional charge lets a small
  # cell span adjacent bins without inflating its total area.
  proc add_rect {var dx dy nx ny x0 y0 x1 y1 charge} {
    upvar 1 $var bins
    set ix [expr {max(0,int(floor($x0/$dx)))}]
    set iy [expr {max(0,int(floor($y0/$dy)))}]
    set ex [expr {min($nx,int(ceil($x1/$dx)))}]
    set ey [expr {min($ny,int(ceil($y1/$dy)))}]
    for {set i $ix} {$i<$ex} {incr i} {
      set wx [expr {min($x1,($i+1)*$dx)-max($x0,$i*$dx)}]
      for {set j $iy} {$j<$ey} {incr j} {
        set wy [expr {min($y1,($j+1)*$dy)-max($y0,$j*$dy)}]
        set q [expr {$wx*$wy*$charge}]
        set id [expr {$j*$nx+$i}]
        if {[info exists bins($id)]} {set q [expr {$q+$bins($id)}]}
        set bins($id) $q
      }
    }
  }

  proc overflow {core cells blocked density nx ny {smooth 1}} {
    lassign $core x0 y0 xr yt
    set width [expr {$xr-$x0}]
    set height [expr {$yt-$y0}]
    set dx [expr {double($width)/$nx}]
    set dy [expr {double($height)/$ny}]
    set total 0.0
    foreach bb $cells {
      lassign $bb l b r t
      set area [expr {double($r-$l)*($t-$b)}]
      set w [expr {$smooth ? min($width,max($r-$l,sqrt(2)*$dx)) : $r-$l}]
      set h [expr {$smooth ? min($height,max($t-$b,sqrt(2)*$dy)) : $t-$b}]
      set x [expr {min($width-$w,max(0.0,0.5*($l+$r-$w)-$x0))}]
      set y [expr {min($height-$h,max(0.0,0.5*($b+$t-$h)-$y0))}]
      add_rect demand $dx $dy $nx $ny $x $y [expr {$x+$w}] [expr {$y+$h}] [expr {$area/($w*$h)}]
      set total [expr {$total+$area}]
    }
    if {$total==0} { return 0.0 }
    foreach bb $blocked {
      lassign $bb l b r t
      add_rect unavailable $dx $dy $nx $ny [expr {$l-$x0}] [expr {$b-$y0}] [expr {$r-$x0}] [expr {$t-$y0}] 1.0
    }
    set excess 0.0
    foreach id [lsort -integer [array names demand]] {
      set fixed [expr {[info exists unavailable($id)] ? $unavailable($id) : 0.0}]
      set cap [expr {$density*max(0.0,$dx*$dy-$fixed)}]
      set excess [expr {$excess+max(0.0,$demand($id)-$cap)}]
    }
    return [expr {min(1.0,$excess/$total)}]
  }

  # Build the union before subtracting area. A halo and its macro can overlap.
  # All polygon sets belong to this pass, even if OpenDB raises an error.
  proc blocked_rects {rectangles} {
    if {![llength $rectangles]} { return {} }
    set shapes {}
    set blocked {}
    try {
      foreach box $rectangles {
        lappend shapes [odb::newSetFromRect {*}$box]
      }
      set merged [odb::orSets $shapes]
      foreach box [odb::getRectangles $merged] {
        lappend blocked [rect $box]
      }
    } finally {
      if {[info exists merged]} { odb::destroySet $merged }
      foreach shape $shapes { odb::destroySet $shape }
    }
    return $blocked
  }

  # The active tier view has already hidden the opposite die's masters.
  proc tier_geometry {block padding} {
    set pad 0
    if {$padding > 0} {
      set site [or_find_site_by_name_in_db $::env(PLACE_SITE)]
      set pad [expr {$padding * [$site getWidth]}]
    }
    set cells {}
    set fixed {}
    set area 0.0
    foreach inst [$block getInsts] {
      set master [$inst getMaster]
      if {![$master isCore] && ![$master isBlock]} { continue }
      set box [rect [$inst getBBox]]
      if {[$master isBlock] || [$inst getPlacementStatus] in {FIRM LOCKED COVER FIXED}} {
        lappend fixed $box
      } else {
        lassign $box x y x1 y1
        lappend cells [list [expr {$x - $pad}] $y [expr {$x1 + $pad}] $y1]
        set area [expr {$area + double($x1 - $x + 2*$pad)*($y1 - $y)}]
      }
    }
    foreach blockage [$block getBlockages] {
      if {[$blockage getMaxDensity] > 0} { continue }
      lappend fixed [rect [$blockage getBBox]]
    }
    return [list $cells [blocked_rects $fixed] $area]
  }

  proc density_schedule {tier density opt} {
    set penalty [dict get $opt penalty]
    set phi [dict get $opt max_phi]
    if {$penalty ne "auto"} {
      if {$phi eq ""} { set phi 1.05 }
      return [list $penalty $phi]
    }

    set block [ord::get_db_block]
    set core [rect [$block getCoreArea]]
    lassign [tier_geometry $block [dict get $opt padding]] cells blocked area
    if {$area == 0} {
      if {$phi eq ""} { set phi 1.05 }
      return [list 0.05 $phi]
    }
    lassign $core l b r t
    lassign [grid [expr {$r-$l}] [expr {$t-$b}] [llength $cells] $area $density [dict get $opt bins]] nx ny
    set room [headroom $core $blocked $area $density]
    set soft [overflow $core $cells $blocked $density $nx $ny]
    set hard [overflow $core $cells $blocked 1.0 $nx $ny 0]
    set penalty [penalty_from_excess $soft $hard]
    if {$phi eq ""} { set phi [growth_limit $penalty $room] }
    puts "INFO(GP): tier=$tier target_excess=$soft movable_excess=$hard headroom=$room"
    puts "INFO(GP): tier=$tier seed_overflow=$soft grid=${nx}x${ny} cells=[llength $cells] density=$density init_density_penalty=$penalty max_phi_coef=$phi"
    return [list $penalty $phi]
  }
}
