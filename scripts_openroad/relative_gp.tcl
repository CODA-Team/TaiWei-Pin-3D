# Map movable cell centers into the 3D core without changing the selected macros.
namespace eval ::relative_gp {
  # Keep timing weights on the placed netlist. In this OpenROAD revision even
  # a virtual resize would rebuild buffer trees before rolling them back.
  # Only change net locks, never instance placement status. Preserve user locks.
  proc with_timing_net_locks {block command} {
    set unlocked {}
    try {
      foreach net [$block getNets] {
        if {![$net isDoNotTouch]} {
          lappend unlocked $net
          $net setDoNotTouch 1
        }
      }
      uplevel 1 $command
    } finally {
      foreach net $unlocked {
        $net setDoNotTouch 0
      }
    }
  }

  proc rect {box} {
    return [list [$box xMin] [$box yMin] [$box xMax] [$box yMax]]
  }

  # Cells may overlap each other at seed time, but not fixed physical obstacles.
  # Project the cell origin onto the nearest feasible edge, including corners
  # formed by adjacent macros. Cache the forbidden origins per tier / cell size.
  proc exclusions {rects w h} {
    set boxes {}
    foreach box $rects {
      lassign $box l b r t
      lappend boxes [list [expr {$l-$w}] [expr {$b-$h}] $r $t]
    }
    return $boxes
  }

  proc project {x y core w h boxes} {
    lassign $core xl yl xr yr
    set xr [expr {$xr-$w}]
    set yr [expr {$yr-$h}]
    if {$xl>$xr || $yl>$yr} { error "Seed cell exceeds 3D core" }
    set x [expr {max($xl,min($xr,$x))}]
    set y [expr {max($yl,min($yr,$y))}]
    if {![llength $boxes]} { return [list $x $y] }
    set xs [list $x]
    set best Inf
    foreach box $boxes {
      lassign $box l b r t
      if {$xl <= $l && $l <= $xr} { lappend xs $l }
      if {$xl <= $r && $r <= $xr} { lappend xs $r }
    }
    foreach xx $xs {
      set dx [expr {abs($x-$xx)}]
      if {$dx >= $best} { continue }
      set down $y
      set up $y
      # Iterate until neither candidate is inside a forbidden interval.
      set moved 1
      while {$moved} {
        set moved 0
        foreach box $boxes {
          lassign $box l b r t
          if {$xx <= $l || $xx >= $r} { continue }
          if {$b < $up && $up < $t} {
            set up $t
            set moved 1
          }
          if {$b < $down && $down < $t} {
            set down $b
            set moved 1
          }
        }
      }
      foreach yy [list $down $up] {
        if {$yy < $yl || $yy > $yr} { continue }
        set dist [expr {$dx+abs($yy-$y)}]
        if {$dist < $best} {
          set best $dist
          set point [list $xx $yy]
        }
      }
      if {$best == 0} { break }
    }
    if {$best == Inf} { error "No space outside fixed obstacles for seed cell" }
    return $point
  }

  proc obstacles {block} {
    set obs [dict create upper {} bottom {}]
    foreach inst [$block getInsts] {
      set master [$inst getMaster]
      if {![$master isBlock] && [$inst getPlacementStatus] ni {LOCKED FIRM COVER FIXED}} { continue }
      set tier [_or_inst_tier $inst]
      if {$tier ni {upper bottom}} { continue }
      lassign [rect [$inst getBBox]] l b r t
      set halo 0
      if {[$master isBlock]} {
        lassign [pin3d_macro_place_halo_for_tier $tier] hx hy
        set halo [expr {round(max($hx,$hy)*[$block getDbUnitsPerMicron])}]
      }
      dict lappend obs $tier [list [expr {$l-$halo}] [expr {$b-$halo}] [expr {$r+$halo}] [expr {$t+$halo}]]
    }
    foreach blockage [$block getBlockages] {
      if {[$blockage isSoft]} { continue }
      set owner [$blockage getInstance]
      set tiers {upper bottom}
      if {$owner ni {NULL ""} && ![$blockage isSystemReserved]} {
        set tier [_or_inst_tier $owner]
        if {$tier in {upper bottom}} { set tiers [list $tier] }
      }
      foreach tier $tiers {dict lappend obs $tier [rect [$blockage getBBox]]}
    }
    return $obs
  }

  proc map_cells {source target} {
    lassign [rect [$source getCoreArea]] x0 y0 x1 y1
    set core [rect [$target getCoreArea]]
    lassign $core xl yl xr yr
    if {$x1 <= $x0 || $y1 <= $y0 || $xr <= $xl || $yr <= $yl} { error "Invalid core area" }
    set sx [expr {double($xr-$xl)/($x1-$x0)}]
    set sy [expr {double($yr-$yl)/($y1-$y0)}]
    set obs [obstacles $target]
    set count 0
    set projected 0
    foreach inst [$target getInsts] {
      set master [$inst getMaster]
      if {![$master isCore] || [$inst getPlacementStatus] in {LOCKED FIRM COVER FIXED}} { continue }
      set tier [_or_inst_tier $inst]
      set name [$inst getName]
      if {$tier ni {upper bottom}} { error "Unknown tier for $name" }
      set old [$source findInst $name]
      # A flat Verilog identifier may escape every hierarchy separator
      # when re-linked. The 2D DEF/ODB can still use the literal slashes.
      # Prefer an exact match. Only reverse a one-to-one spelling change.
      if {$old eq "NULL" && [string first {\/} $name] >= 0} {
        set literal [string map [list {\/} /] $name]
        if {[string map [list / {\/}] $literal] eq $name
            && [$target findInst $literal] eq "NULL"} {
          set old [$source findInst $literal]
        }
      }
      if {$old in {NULL ""} || [$old getPlacementStatus] in {NONE UNPLACED}} {
        error "Missing placed 2D source for $name; check ORD_PARTITION_INPUT"
      }
      set box [$old getBBox]
      set w [$master getWidth]
      set h [$master getHeight]
      set x [expr {round($xl+(0.5*([$box xMin]+[$box xMax])-$x0)*$sx-0.5*$w)}]
      set y [expr {round($yl+(0.5*([$box yMin]+[$box yMax])-$y0)*$sy-0.5*$h)}]
      if {![info exists cache($tier,$w,$h)]} {
        set cache($tier,$w,$h) [exclusions [dict get $obs $tier] $w $h]
      }
      lassign [project $x $y $core $w $h $cache($tier,$w,$h)] xx yy
      if {$xx != $x || $yy != $y} { incr projected }
      $inst setLocation $xx $yy
      $inst setPlacementStatus PLACED
      incr count
    }
    puts "INFO(GP): mapped_2d=$count projected=$projected"
  }

  proc seed {block path} {
    # Use a separate database so a portable 2D DEF cannot replace the
    # active 3D technology, rows, tier policy or netlist.
    set db [odb::dbDatabase_create]
    try {
      if {[file extension $path] eq ".odb"} {
        odb::read_db $db $path
      } else {
        set lefs [lindex [_get GP_SEED_INPUTS] 0]
        if {![llength $lefs]} { error "Missing 2D LEFs for $path" }
        # A technology-only LEF can create the tech without returning a library.
        foreach lef $lefs {
          if {![file isfile $lef]} { error "Missing 2D LEF: $lef" }
          odb::read_lef $db $lef
        }
        if {[$db getTech] in {NULL ""} || ![llength [$db getLibs]]} {
          error "Failed to load 2D technology and masters for $path"
        }
        odb::read_def [$db getTech] $path
      }
      set chip [$db getChip]
      if {$chip in {NULL ""} || [$chip getBlock] in {NULL ""}} { error "Invalid 2D seed: $path" }
      map_cells [$chip getBlock] $block
    } finally {
      odb::dbDatabase_destroy $db
    }
  }
}
