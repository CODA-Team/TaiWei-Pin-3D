# 3D supply procedures. Loading this file never starts a design or a PDN stage.
namespace eval ::pin3d_pdn {
  variable common_dir [file normalize [file dirname [info script]]]
  variable trims {}
}

# Load lazily, including when a later stage reopens an existing TSV design.
proc pin3d_pdn::profile {} {
  variable config
  if {![info exists config]} {
    if {![info exists ::env(PDN_3D_CONFIG)] || ![file isfile $::env(PDN_3D_CONFIG)]} {
      error "No 3D supply configuration for $::env(PLATFORM)"
    }
    set config [source $::env(PDN_3D_CONFIG)]
    # Common feed pitch in um. Used by TSV candidates and GRT.
    dict set config tile 16.0
  }
  return $config
}

proc pin3d_pdn::fit_vias {tier taps} {
  set adjust [dict get [profile] ${tier}_fit]
  if {$adjust ne ""} { $adjust $tier $taps }
}

# Row and supply handoff, shared with tier_policy.tcl.
proc pin3d_pdn::tsvs {} {
  set result {}
  foreach inst [[ord::get_db_block] getInsts] {
    if {[string match PIN3D_TSV_*_bottom [[$inst getMaster] getName]]} { lappend result $inst }
  }
  return $result
}

proc pin3d_pdn::lock_tsv {inst} {
  $inst setPlacementStatus LOCKED
  set polarity [lindex [split [[$inst getMaster] getName] _] end-2]
  set block [ord::get_db_block]
  set net_name BOT_$polarity
  set net [$block findNet $net_name]
  if {$net eq "NULL"} { set net [odb::dbNet_create $block $net_name] }
  $net setSigType [expr {$polarity eq "VDD" ? "POWER" : "GROUND"}]
  set iterm [$inst findITerm $polarity]
  if {$iterm eq "NULL"} { error "TSV [$inst getName] has no $polarity pin" }
  if {[$iterm getNet] ne $net} { $iterm connect $net }
}

# The row builder applies the SRAM halo to every active BLOCK. The TSV LEF
# already includes its keepout. Hide only these masters during macro halo
# creation, then restore them before cutting rows with the TSV clearance.
proc pin3d_pdn::rebuild_rows {site tier} {
  set taps [tsvs]
  set hidden {}
  try {
    foreach tap $taps {
      set master [$tap getMaster]
      if {[$master getType] eq "BLOCK"} {
        lappend hidden $master
        $master setType COVER
      }
    }
    ::or_rebuild_rows_for_site $site $tier
  } finally {
    foreach master $hidden { $master setType BLOCK }
  }
  if {![llength $taps]} { return }
  foreach inst $taps { lock_tsv $inst }
  cut_tsv_rows $tier $taps
  limit_rows_to_rails $tier
}

# PDNGEN may trim a followpin farther than cut_rows trimmed its placement
# row. On every tier rebuild, allow sites only between two real PG rails.
proc pin3d_pdn::limit_rows_to_rails {tier} {
  set block [ord::get_db_block]
  set layer [expr {$tier eq "bottom" ? "M1" : "M1_m"}]
  set rails {}
  foreach name {BOT_VDD BOT_VSS} {
    foreach swire [[$block findNet $name] getSWires] {
      foreach wire [$swire getWires] {
        if {[$wire isVia] || [$wire getWireShapeType] ne "FOLLOWPIN"
            || [[$wire getTechLayer] getName] ne $layer} { continue }
        lassign [rectangle $wire] x y r t
        dict lappend rails [expr {($y+$t)/2}] [list $x $r $name]
      }
    }
  }
  if {![dict size $rails]} { return }
  foreach row [$block getRows] {
    lassign [rectangle [$row getBBox]] x y r t
    set step [$row getSpacing]
    set spans {}
    if {[dict exists $rails $y] && [dict exists $rails $t]} {
      foreach bottom [dict get $rails $y] {
        lassign $bottom a b net
        foreach top [dict get $rails $t] {
          lassign $top c d other
          if {$net eq $other} { continue }
          set start [expr {(max($x,$a,$c)-$x+$step-1)/$step}]
          set end [expr {(min($r,$b,$d)-$x)/$step}]
          if {$end > $start} { lappend spans [list $start [expr {$end-$start}]] }
        }
      }
    }
    if {$spans eq [list [list 0 [$row getSiteCount]]]} { continue }
    foreach span $spans {
      lassign $span start count
      odb::dbRow_create $block [$row getName]_pg$start [$row getSite] \
        [expr {$x+$start*$step}] $y [$row getOrient] HORIZONTAL $count $step
    }
    odb::dbRow_destroy $row
  }
  if {![llength [$block getRows]]} { error "No powered $tier rows after rail clipping" }
}

# Preserve the macro halo and the TSV corner clearance on every row rebuild.
proc pin3d_pdn::cut_tsv_rows {tier taps} {
  lassign [pin3d_macro_place_halo_for_tier $tier] hx hy
  set dx 0
  set dy 0
  if {$tier eq "bottom"} {
    lassign [rail_clearance] dx dy
    # DPL rounds a fixed BLOCK origin to the nearest row before checking
    # its footprint. Cover the rounded as well as the exact keepout.
    set site [[lindex [[ord::get_db_block] getRows] 0] getSite]
    set dx [expr {max($dx, [$site getWidth])}]
    set dy [expr {max($dy, ([$site getHeight]+1)/2)}]
  }
  foreach inst $taps { $inst setHalo $dx $dy $dx $dy false }
  try {
    ::cut_rows -halo_width_x [expr {max(2.0,$hx)}] -halo_width_y [expr {max(2.0,$hy)}]
  } finally {
    foreach inst $taps { $inst setHalo 0 0 0 0 false }
  }
  # make_rows can leave fragments too short for both polarities.
  set rows [[ord::get_db_block] getRows]
  if {![llength $rows]} { error "No $tier rows after PG keepouts" }
  set height [ord::dbu_to_microns [[[lindex $rows 0] getSite] getHeight]]
  lassign [mesh [dict get [profile] ${tier}_local] $height 0] _ pitch
  set limit [ord::microns_to_dbu [expr {2*$pitch}]]
  foreach row [[ord::get_db_block] getRows] {
    if {[[$row getBBox] dx] < $limit} { odb::dbRow_destroy $row }
  }
}

# The same clearance applies when a later tier transition rebuilds the rows.
proc pin3d_pdn::rail_clearance {} {
  set p [profile]
  set tech [ord::get_db_tech]
  set m1 [$tech findLayer M1]
  set spacing [$m1 getSpacing]
  set half [expr {[ord::microns_to_dbu [dict get $p rail_width]]/2}]
  set minimum [expr {$spacing+$half}]
  set gap $minimum
  set adjust [dict get $p clearance]
  if {$adjust ne ""} { lassign [$adjust $tech $gap $minimum] gap minimum }
  return [list $spacing $gap $minimum]
}

# Geometry and automatic TSV placement.

proc pin3d_pdn::rectangles_overlap {a b} {
  lassign $a ax ay ax2 ay2
  lassign $b bx by bx2 by2
  expr {$ax < $bx2 && $ax2 > $bx && $ay < $by2 && $ay2 > $by}
}

proc pin3d_pdn::rectangle {box} {
  list [$box xMin] [$box yMin] [$box xMax] [$box yMax]
}

proc pin3d_pdn::contains {outer inner} {
  lassign $outer x1 y1 x2 y2
  lassign $inner a1 b1 a2 b2
  expr {$x1 <= $a1 && $y1 <= $b1 && $x2 >= $a2 && $y2 >= $b2}
}

proc pin3d_pdn::nearest_track {tracks pos} {
  if {![llength $tracks]} { error "Missing track grid for via stack" }
  set k [lsearch -bisect -integer $tracks $pos]
  if {$k < 0} { return [lindex $tracks 0] }
  set a [lindex $tracks $k]
  set b [lindex $tracks $k+1]
  if {$b eq "" || $pos-$a < $b-$pos} { return $a }
  return $b
}

# Respect the bottom macro-placement halo and any explicit hard instance halo.
# TSV SIZE already contains its own KOZ, so existing TSVs need no extra halo.
proc pin3d_pdn::macro_keepout {inst} {
  set box [$inst getBBox]
  lassign {0 0 0 0} left bottom right top
  if {![string match PIN3D_TSV_* [[$inst getMaster] getName]]} {
    if {[llength [info commands ::pin3d_macro_place_halo_for_tier]]} {
      lassign [pin3d_macro_place_halo_for_tier bottom] hx hy
      set left [ord::microns_to_dbu $hx]
      set right $left
      set bottom [ord::microns_to_dbu $hy]
      set top $bottom
    }
    set halo [$inst getHalo]
    if {$halo ne "NULL" && ![$halo isSoft]} {
      set halo [$inst getTransformedHalo]
      set left [expr {max($left, [$halo xMin])}]
      set bottom [expr {max($bottom, [$halo yMin])}]
      set right [expr {max($right, [$halo xMax])}]
      set top [expr {max($top, [$halo yMax])}]
    }
  }
  list [expr {[$box xMin] - $left}] [expr {[$box yMin] - $bottom}] \
       [expr {[$box xMax] + $right}] [expr {[$box yMax] + $top}]
}

# Both dies use the same track and row budgets. Round the same-net pitch
# to an even number of tracks and choose the closest legal per-net width.
proc pin3d_pdn::mesh {layer row_height level} {
  set metal [[ord::get_db_tech] findLayer $layer]
  set track [$metal getPitch]
  # Allow a wide cell with second-metal pins to fit between pairs:
  # DPL also reserves the next layer for signal access.
  lassign [lindex {{64 9} {60 16}} $level] tracks rows
  set limit [ord::microns_to_dbu [expr {$rows*$row_height}]]
  # Independent scaling of the main mesh on both dies, before snapping.
  set width_scale [_get PDN_MESH_WIDTH_SCALE 1.0]
  set pitch_scale [_get PDN_MESH_PITCH_SCALE 1.0]
  foreach key {PDN_MESH_WIDTH_SCALE PDN_MESH_PITCH_SCALE} scale [list $width_scale $pitch_scale] {
    if {![string is double -strict $scale] || !($scale > 0 && $scale < Inf)} {
      error "$key must be a finite positive number"
    }
  }
  set pairs [expr {min($tracks/2, $limit/(2*$track))}]
  set pitch [expr {2*$track*round($pairs*$pitch_scale)}]
  set target [expr {0.14*(2*$track*$pairs)*$width_scale}]
  set width [expr {max(1,round($target/$track))*$track}]
  set table [odb::dbStringProperty_find $metal LEF58_WIDTHTABLE]
  if {$table ne "NULL"} {
    set best Inf
    foreach um [regexp -all -inline {[0-9]+[.][0-9]+} [$table getValue]] {
      set candidate [ord::microns_to_dbu $um]
      set delta [expr {abs($candidate-$target)}]
      if {$delta < $best} { set best $delta; set width $candidate }
    }
  }
  if {2*$width >= $pitch} { error "$layer mesh pitch cannot fit a VDD/VSS stripe pair" }
  return [list [ord::dbu_to_microns $width] [ord::dbu_to_microns $pitch]]
}

# Center coordinates are integer DBU. Each trial re-enumerates the same
# legal sites from the macro checkpoint and receives only selection indices.
proc pin3d_pdn::candidate_sites {} {
  variable macro_boxes
  set p [profile]
  set block [ord::get_db_block]
  lassign [rectangle [$block getCoreArea]] lx ly ux uy
  set tech [ord::get_db_tech]
  set grid [$tech getManufacturingGrid]
  set pitch [dict get $p tile]
  if {[dict get $p snap]} {
    set tracks [[$block findTrackGrid [$tech findLayer [dict get $p feed]]] getGridX]
  }
  set step [dict get $p step]
  set offset [dict get $p offset]
  set blocked {}
  foreach inst [$block getInsts] {
    if {[[$inst getMaster] isBlock] && [$inst isPlaced] &&
        [pin3d_pdn_macro_tier_of_inst $inst] eq "bottom"} {
      lappend blocked [macro_keepout $inst]
    }
  }
  set margin [ord::microns_to_dbu 1.5]
  set macro_boxes $blocked
  set sites {}
  foreach net {BOT_VDD BOT_VSS} shift {0 0.5} {
    set begin [expr {$lx+[ord::microns_to_dbu [expr {2+$shift*$pitch}]]}]
    for {set x0 $begin} {$x0 < $ux-$margin} {incr x0 [ord::microns_to_dbu $pitch]} {
      set x $x0
      if {[dict get $p snap]} { set x [nearest_track $tracks $x0] }
      if {$x < $lx+$margin || $x > $ux-$margin} { continue }
      for {set y [expr {$ly+[ord::microns_to_dbu $offset]}]} {$y < $uy-$margin} {incr y [ord::microns_to_dbu $step]} {
        if {($x-$margin)%$grid || ($y-$margin)%$grid} { continue }
        set box [list [expr {$x-$margin}] [expr {$y-$margin}] [expr {$x+$margin}] [expr {$y+$margin}]]
        set ok 1
        foreach rect $blocked {
          if {[rectangles_overlap $box $rect]} { set ok 0; break }
        }
        if {$ok} { lappend sites [list $net $x $y] }
      }
    }
  }
  if {[dict exists $p site_filter]} { return [[dict get $p site_filter] $sites] }
  return $sites
}

proc pin3d_pdn::seed_sites {sites} {
  lassign [rectangle [[ord::get_db_block] getCoreArea]] lx ly ux uy
  set dbu [[ord::get_db_tech] getDbUnitsPerMicron]
  # One initial TSV per six feed-pitch by site-step rectangles.
  set p [profile]
  set density [_get PDN_TSV_PER_MM2 [expr {1e6/(6.0*[dict get $p tile]*[dict get $p step])}]]
  if {!($density > 0)} { error "PDN_TSV_PER_MM2 must be positive" }
  set count [expr {max(1,round($density*($ux-$lx)*($uy-$ly)/(2e6*$dbu*$dbu)))}]
  set initial {}
  foreach net {BOT_VDD BOT_VSS} {
    set distance {}
    foreach site $sites {
      lassign $site rail x y
      if {$rail eq $net} { dict set distance [list $x $y] Inf }
    }
    if {![dict size $distance]} { error "No legal uniform TSV sites on $net" }
    # Maximize distance from previously selected taps, starting near the center.
    set tx [expr {($lx+$ux)/2}]
    set ty [expr {($ly+$uy)/2}]
    for {set i 0} {$i < $count && [dict size $distance]} {incr i} {
      set best -Inf
      dict for {point d} $distance {
        lassign $point x y
        set d2 [expr {($x-$tx)**2+($y-$ty)**2}]
        if {$i} { dict set distance $point [set d [expr {min($d,$d2)}]] }
        set score [expr {$i ? $d : -$d2}]
        if {$score > $best} { set pick $point; set best $score }
      }
      lassign $pick tx ty
      lappend initial [list $net $tx $ty]
      dict unset distance $pick
    }
  }
  return [lsort $initial]
}

# Move only along the vertical feed stripe, before LOCKED and before row cuts.
# Clear the two nearest outside rail centerlines without losing another row.
# If that would collide with any original or accepted KOZ, cut the row instead.
proc pin3d_pdn::align_rails {entries boxes keepouts core grid} {
  set row [lindex [[ord::get_db_block] getRows] 0]
  if {$row eq ""} { error "No bottom rows for TSV clearance" }
  set origin [[$row getBBox] yMin]
  set pitch [[$row getSite] getHeight]
  lassign [rail_clearance] _ gap minimum
  for {set i 0} {$i < [llength $entries]} {incr i} {
    lassign [lindex $boxes $i] x y r t
    set below [expr {($y-$origin)%$pitch}]
    set above [expr {($origin-$t)%$pitch}]
    # Keep positions meeting parallel spacing. The full corner halo still
    # applies to row cuts. When a move is needed, clear both rules at once.
    if {$below >= $minimum && $above >= $minimum} { continue }
    set lo [expr {$y-$below+$gap}]
    set hi [expr {$y+$above-$gap}]
    if {$lo > $hi} { continue }
    set new [expr {max($lo,min($hi,$y))}]
    set new [expr {$new + ($new > $y ? (-$new)%$grid : -($new%$grid))}]
    set top [expr {$t+$new-$y}]
    if {$new < $lo || $new > $hi || $new < [$core yMin] || $top > [$core yMax]} { continue }
    set candidate [list $x $new $r $top]
    set clear 1
    foreach other [concat [lreplace $boxes $i $i] [dict values $keepouts]] {
      if {[rectangles_overlap $candidate $other]} { set clear 0; break }
    }
    if {!$clear} { continue }
    lset boxes $i $candidate
    lset entries $i 3 $new
  }
  return $entries
}

proc pin3d_pdn::insert_tsvs {sites} {
  set landing [dict get [profile] landing]
  set block [ord::get_db_block]
  set core [$block getCoreArea]
  set grid [[ord::get_db_tech] getManufacturingGrid]
  set entries {}
  set boxes {}
  # Placement is immutable until the whole batch has passed validation.
  # Compute macro halos once instead of scanning every cell for every TSV.
  set keepouts {}
  foreach inst [$block getInsts] {
    if {[[$inst getMaster] isBlock] && [$inst isPlaced]} {
      dict set keepouts [$inst getName] [macro_keepout $inst]
    }
  }
  set rails {}
  foreach site $sites {
    lassign $site net cx cy
    if {$net ni {BOT_VDD BOT_VSS}} { error "Unexpected TSV net $net" }
    dict set rails $net 1
    set polarity [string range $net 4 end]
    set name tsv_[string tolower $polarity]_${cx}_${cy}_bottom
    set master [[ord::get_db] findMaster PIN3D_TSV_${polarity}_${landing}_bottom]
    if {$master eq "NULL"} { error "Missing TSV master for $net on $landing" }
    set x [expr {$cx-[$master getWidth]/2}]
    set y [expr {$cy-[$master getHeight]/2}]
    set box [list $x $y [expr {$x+[$master getWidth]}] [expr {$y+[$master getHeight]}]]
    if {$x%$grid || $y%$grid || ![contains [rectangle $core] $box]} { error "Illegal TSV site $site" }
    foreach other $boxes {
      if {[rectangles_overlap $box $other]} { error "TSV $name: overlapping KOZs" }
    }
    dict for {macro keepout} $keepouts {
      if {[rectangles_overlap $box $keepout]} { error "TSV $name overlaps $macro or its halo" }
    }
    lappend entries [list $name $master $x $y]
    lappend boxes $box
  }
  if {[dict size $rails] != 2} { error "Need both VDD and VSS TSVs" }
  set taps {}
  foreach entry [align_rails $entries $boxes $keepouts $core $grid] {
    lassign $entry name master x y
    set inst [odb::dbInst_create $block $master $name]
    $inst setLocation $x $y
    lock_tsv $inst
    lappend taps $inst
  }
  return $taps
}

# A landing always connects through a via to the next vertical feed.
proc pin3d_pdn::add_tsv_grids {taps p} {
  foreach inst $taps {
    set name tsv_[$inst getName]
    define_pdn_grid -macro -name $name -instances [list [$inst getName]] \
      -voltage_domains {Core} -grid_over_pg_pins -halo 0
    add_pdn_connect -grid $name -layers [list [dict get $p landing] [dict get $p feed]] \
      {*}[dict get $p via_options]
  }
}

# Shared supply domain, macro access and PDNGEN.

# Bind each tier once. Check both tiers again after generation or DEF reload.
proc pin3d_pdn::pg_pins {stage} {
  set block [ord::get_db_block]
  set nets [dict create POWER [$block findNet BOT_VDD] GROUND [$block findNet BOT_VSS]]
  set pins 0
  set macros 0
  foreach inst [$block getInsts] {
    if {$stage ne "verify"} {
      set bottom [expr {[pin3d_pdn_macro_tier_of_inst $inst] eq "bottom"}]
      if {($stage eq "bottom") != $bottom} { continue }
    }
    set before $pins
    foreach term [$inst getITerms] {
      set type [[$term getMTerm] getSigType]
      if {![dict exists $nets $type]} { continue }
      set expected [dict get $nets $type]
      if {$expected eq "NULL"} { error "3D PDN missing $type net" }
      if {$stage ne "verify" && [$term getNet] eq "NULL"} {
        $term connect $expected
        $term setSpecial
      }
      if {[$term getNet] ne $expected} {
        error "3D PG pin [$inst getName]/[[$term getMTerm] getName] is not bound to [$expected getName]"
      }
      incr pins
    }
    if {$pins > $before && [$inst isFixed] && ![string match PIN3D_TSV_* [[$inst getMaster] getName]]} { incr macros }
  }
  return [list $pins $macros]
}

# Target the TSV footprint. For width-table layers grow symmetrically
# from the minimum width by whole tracks, staying inside the keepout.
proc pin3d_pdn::feed_width {layer} {
  set metal [[ord::get_db_tech] findLayer $layer]
  set pitch [$metal getPitch]
  set limit [ord::microns_to_dbu 3]
  if {[odb::dbStringProperty_find $metal LEF58_WIDTHTABLE] ne "NULL"} {
    set base [$metal getWidth]
    return [ord::dbu_to_microns [expr {$base+(($limit-$base)/(2*$pitch))*2*$pitch}]]
  }
  return [ord::dbu_to_microns [expr {max(1,round(double($limit)/$pitch))*$pitch}]]
}

proc pin3d_pdn::prepare {tier taps} {
  set p [profile]
  set tech [ord::get_db_tech]
  foreach layer [dict get $p faces] {
    if {[$tech findLayer $layer] eq "NULL"} { error "3D PDN requires layer $layer" }
  }
  set hb [$tech findVia hb_layer_0]
  if {$hb eq "NULL"} { error "Technology has no hb_layer_0 HBT" }
  if {[list [[$hb getBottomLayer] getName] [[$hb getTopLayer] getName]] ne [dict get $p faces]} {
    error "Configured HBT faces do not match the technology's hb_layer_0 via"
  }
  pg_pins $tier
  set grid [expr {$tier eq "bottom" ? "BOT" : "TOP"}]
  if {$tier eq "bottom"} { add_tsv_grids $taps $p }
  foreach stripe [dict get $p ${tier}_stripes] {
    lassign $stripe layer role
    set width [expr {$role eq "feed" ? [feed_width $layer] : 0.8}]
    set pitch [dict get $p tile]
    if {$layer in [dict get $p faces]} {
      # Keep both polarities within 40% of the bond-face metal. Use an
      # even track multiple so all crossings remain on the routing grid.
      set unit [expr {2.0*[ord::dbu_to_microns [[$tech findLayer $layer] getPitch]]}]
      set pitch [expr {max(2,ceil(5.0*$width/$unit))*$unit}]
    }
    add_pdn_stripe -grid $grid -layer $layer -width $width -pitch $pitch \
      -offset 2 -snap_to_grid -nets {BOT_VDD BOT_VSS}
  }
  foreach pair [dict get $p ${tier}_links] {
    add_pdn_connect -grid $grid -layers $pair
  }
  if {$tier eq "upper"} { add_upper_macro_access $p; return }
  set index 0
  foreach inst [[ord::get_db_block] getInsts] {
    set master [$inst getMaster]
    if {![$master isBlock] || [string match PIN3D_TSV_* [$master getName]]} { continue }
    if {[pin3d_pdn_macro_tier_of_inst $inst] ne $tier} { continue }
    set name PG3D_${tier}_[incr index]
    define_pdn_grid -macro -name $name -instances [list [$inst getName]] \
      -voltage_domains {Core} -grid_over_boundary -halo [dict get $p halo]
    foreach spec [dict get $p macro_stripes] {
      lassign $spec layer width pitch offset snap
      add_pdn_stripe -grid $name -layer $layer -width $width -pitch $pitch -offset $offset \
        {*}$snap -nets {BOT_VDD BOT_VSS} -extend_to_boundary
    }
    foreach pair [dict get $p macro_links] { add_pdn_connect -grid $name -layers $pair }
  }
}

# InstanceGrid::checkSetup assumes access toward increasing routing levels.
# A mirrored upper die needs the opposite direction. Keep its LEF/OBS intact,
# draw local access straps on real tracks, and let ExistingGrid connect those
# straps to the actual fixed PG PIN geometry and the top mesh.
proc pin3d_pdn::add_upper_macro_access {p} {
  set block [ord::get_db_block]
  set tech [ord::get_db_tech]
  set patterns [dict get $p upper_access]
  set wires [dict create]
  foreach net {BOT_VDD BOT_VSS} {
    dict set wires $net [odb::dbSWire_create [$block findNet $net] ROUTED]
  }
  set core [$block getCoreArea]
  # Upper access straps must extend beyond the silicon bbox to give an
  # intersecting mesh stripe room for its full via enclosure. In ASAP7 a
  # bbox-only strap can overlap M6_m by just 9--33 nm at an SRAM edge.
  # Extend along the vertical straps only: expanding X would add new straps
  # that graze the side of M4_m macro pins without a complete via enclosure.
  lassign [dict get $p upper_halo] hx hy
  set halo_x [ord::microns_to_dbu $hx]
  set halo_y [ord::microns_to_dbu $hy]
  set align [dict get $p upper_track]
  if {$align ne ""} {
    # The ASAP7 M6 width table advances by two tracks. All legal stripes
    # therefore have the same edge phases. An M5 strap ending on the near
    # edge crosses the next stripe by zero or at least one full pitch.
    set mesh [$tech findLayer $align]
    set grid [$block findTrackGrid $mesh]
    if {$grid eq "NULL"} { error "Missing $align tracks for upper macro access" }
    set tracks [$grid getGridY]
    if {[llength $tracks] < 2} { error "Insufficient $align tracks for upper macro access" }
    set pitch [expr {[lindex $tracks 1]-[lindex $tracks 0]}]
    set lower [expr {[lindex $tracks 0]-[$mesh getWidth]/2}]
    set upper [expr {[lindex $tracks 0]+[$mesh getWidth]/2}]
  }
  set count 0
  foreach inst [$block getInsts] {
    if {![[$inst getMaster] isBlock] || [pin3d_pdn_macro_tier_of_inst $inst] ne "upper"} { continue }
    set box [$inst getBBox]
    set lx [expr {max([$core xMin], [$box xMin]-$halo_x)}]
    set ux [expr {min([$core xMax], [$box xMax]+$halo_x)}]
    set ly [expr {[$box yMin]-$halo_y}]
    set uy [expr {[$box yMax]+$halo_y}]
    if {$align ne ""} {
      set ly [expr {$ly-($ly-$upper)%$pitch}]
      set uy [expr {$uy+($lower-$uy)%$pitch}]
    }
    set ly [expr {max([$core yMin], $ly)}]
    set uy [expr {min([$core yMax], $uy)}]
    foreach pattern $patterns {
      lassign $pattern lname direction width gap
      set layer [$tech findLayer $lname]
      set tracks [$block findTrackGrid $layer]
      if {$tracks eq "NULL"} { error "Missing routing tracks for $lname" }
      if {$direction eq "HORIZONTAL"} {
        set coords [$tracks getGridY]
      } else {
        set coords [$tracks getGridX]
      }
      if {[llength $coords] < 2} { error "Insufficient $lname tracks for macro access" }
      set step [expr {[lindex $coords 1]-[lindex $coords 0]}]
      set stride [expr {max(1, int(round(double([ord::microns_to_dbu $gap])/$step)))}]
      set half [expr {[ord::microns_to_dbu $width]/2}]
      for {set i 0; set ordinal 0} {$i < [llength $coords]} {incr i $stride; incr ordinal} {
        set c [lindex $coords $i]
        if {$direction eq "HORIZONTAL"} {
          if {$c-$half < $ly || $c+$half > $uy} { continue }
          set rect [list $lx [expr {$c-$half}] $ux [expr {$c+$half}]]
        } else {
          if {$c-$half < $lx || $c+$half > $ux} { continue }
          set rect [list [expr {$c-$half}] $ly [expr {$c+$half}] $uy]
        }
        set net [expr {$ordinal % 2 == 0 ? "BOT_VDD" : "BOT_VSS"}]
        if {[odb::dbSBox_create [dict get $wires $net] $layer {*}$rect STRIPE] eq "NULL"} {
          error "Failed to create $lname macro PG access strap"
        }
      }
    }
    incr count
  }
  if {$count > 0} {
    define_pdn_grid -existing -name PG3D_UPPER_ACCESS
    foreach pair [dict get $p upper_macro_links] {
      add_pdn_connect -grid PG3D_UPPER_ACCESS -layers $pair
    }
  }
}

# Parse every Build marker. Never treat a partial or unfamiliar report as clean.
proc pin3d_pdn::failed_intersections {path} {
  set report [join [lines $path] "\n"]
  if {$report eq ""} { return {} }
  set types [regexp -all -inline -line {^violation type: (\S+)} $report]
  if {![llength $types]} { error "Unrecognized PDN via report: $path" }
  set count 0
  foreach {match reason} $types {
    if {$reason eq "Build"} {
      incr count
    } elseif {$reason ni {Obstructed Overlapping Ripup}} {
      error "3D PDN via $reason failure; see $path"
    }
  }
  set failures {}
  foreach {match lo hi net x y r t} [regexp -all -inline -line -expanded {
        ^violation\s+type:\s+Build\s+-.*-\s+(\S+)\s+->\s+(\S+)\s*\n
        \s*srcs:\s+net:(\S+)\s*\n
        \s*bbox\s*=\s*\(([-.0-9]+),\s*([-.0-9]+)\)\s*-\s*\(([-.0-9]+),\s*([-.0-9]+)\)
      } $report] {
    set box [lmap v [list $x $y $r $t] {ord::microns_to_dbu $v}]
    lappend failures [list $net $box $lo $hi]
  }
  if {[llength $failures] != $count} { error "Incomplete Build markers: $path" }
  return [lsort -unique $failures]
}

# A narrow X overlap clips a horizontal stripe end, a narrow Y overlap a
# vertical end. Limit the temporary OBS to the actual reported intersection.
proc pin3d_pdn::short_end {failure} {
  lassign $failure net box lo hi
  lassign $box x y r t
  set dx [expr {$r-$x}]
  set dy [expr {$t-$y}]
  if {$net ni {BOT_VDD BOT_VSS} || min($dx,$dy) <= 0 || $dx == $dy} { return {} }
  set tech [ord::get_db_tech]
  set a [$tech findLayer $lo]
  set b [$tech findLayer $hi]
  if {$a eq "NULL" || $b eq "NULL" || [$a getDirection] eq [$b getDirection]} { return {} }
  set dir [expr {$dx < $dy ? "HORIZONTAL" : "VERTICAL"}]
  set layer [expr {[$a getDirection] eq $dir ? $a : $b}]
  if {[$layer getDirection] ne $dir || min($dx,$dy) >= [$layer getPitch]} { return {} }
  return $layer
}

# An extension must fit in free space. Conservatively exclude whole macros
# (including TSVs), block OBS, terminals, nearby wires and existing via pads.
proc pin3d_pdn::free_end {block delta layer wires} {
  lassign $delta x y r t
  if {![contains [rectangle [$block getCoreArea]] $delta]} { return 0 }
  set width [expr {max($r-$x,$t-$y)}]
  set gap [expr {max([$layer getPitch]+[$layer getWidth],[$layer getSpacing $width $width])}]
  set area [list [expr {$x-$gap}] [expr {$y-$gap}] [expr {$r+$gap}] [expr {$t+$gap}]]
  foreach inst [$block getInsts] {
    if {[[$inst getMaster] isBlock] && [$inst isPlaced] &&
        [rectangles_overlap $area [rectangle [$inst getBBox]]]} { return 0 }
  }
  foreach obs [$block getObstructions] {
    if {[rectangles_overlap $area [rectangle [$obs getBBox]]]} { return 0 }
  }
  foreach term [$block getBTerms] {
    foreach pin [$term getBPins] {
      foreach box [$pin getBoxes] {
        if {[$box getTechLayer] eq $layer && [rectangles_overlap $area [rectangle $box]]} { return 0 }
      }
    }
  }
  foreach name {BOT_VDD BOT_VSS} {
    foreach swire [[$block findNet $name] getSWires] {
      foreach shape [$swire getWires] {
        if {$shape in $wires || ![rectangles_overlap $area [rectangle $shape]]} { continue }
        if {![$shape isVia]} {
          if {[$shape getTechLayer] eq $layer} { return 0 }
        } else {
          foreach pad [$shape getViaBoxes 0] {
            if {[[$pad getTechLayer] getName] eq [$layer getName] && [rectangles_overlap $area [rectangle $pad]]} { return 0 }
          }
        }
      }
    }
  }
  return 1
}

# Nearest in-range track, accounting for both edges of the via enclosure.
proc pin3d_pdn::pad_track {tracks center left right} {
  set start [expr {1+[lsearch -integer -bisect $tracks [expr {$left-1}]]}]
  set end [lsearch -integer -bisect $tracks $right]
  if {$start > $end} { return {} }
  return [nearest_track [lrange $tracks $start $end] $center]
}

# Repair a physical STRIPE/STRIPE crossing only. Use an existing technology
# via and both real pad enclosures. Do not change rail widths, TSVs or pins.
proc pin3d_pdn::extend_end {failure} {
  lassign $failure name box lo hi
  set layer [short_end $failure]
  if {$layer eq ""} { return 0 }
  set block [ord::get_db_block]
  set tech [ord::get_db_tech]
  set via {}
  foreach v [$tech getVias] {
    if {[$v isDefault] && [[$v getBottomLayer] getName] eq $lo &&
        [[$v getTopLayer] getName] eq $hi} { set via $v; break }
  }
  if {$via eq ""} { return 0 }
  foreach pad [$via getBoxes] {
    set metal [$pad getTechLayer]
    if {[$metal getType] eq "ROUTING"} { set pads([$metal getName]) [rectangle $pad] }
  }
  foreach swire [[$block findNet $name] getSWires] {
    foreach wire [$swire getWires] {
      if {[$wire isVia] || [$wire getWireShapeType] ne "STRIPE"} { continue }
      set tag [[$wire getTechLayer] getName]
      if {$tag ni [list $lo $hi] || ![contains [rectangle $wire] $box]} { continue }
      if {[info exists stripe($tag)]} { return 0 }
      set stripe($tag) $wire
      set owner($tag) $swire
    }
  }
  lassign $box l b r t
  foreach tag [list $lo $hi] {
    if {![info exists stripe($tag)] || ![info exists pads($tag)]} { return 0 }
    set metal [$stripe($tag) getTechLayer]
    set grid [$block findTrackGrid $metal]
    if {$grid eq "NULL"} { return 0 }
    lassign [rectangle $stripe($tag)] x0 y0 x1 y1
    lassign $pads($tag) a c d e
    if {[$metal getDirection] eq "VERTICAL"} {
      set x [pad_track [$grid getGridX] [expr {($l+$r)/2}] [expr {$x0-$a}] [expr {$x1-$d}]]
      if {$x eq ""} { return 0 }
    } else {
      set y [pad_track [$grid getGridY] [expr {($b+$t)/2}] [expr {$y0-$c}] [expr {$y1-$e}]]
      if {$y eq ""} { return 0 }
    }
  }
  set tag [$layer getName]
  set old [rectangle $stripe($tag)]
  set new $old
  set delta $old
  set step [$tech getManufacturingGrid]
  if {$step <= 0 || $x%$step || $y%$step} { return 0 }
  set changed 0
  foreach n [list $lo $hi] {
    set rect [rectangle $stripe($n)]
    set pad [lmap v $pads($n) offset [list $x $y $x $y] {expr {$v+$offset}}]
    if {$n ne $tag} {
      if {![contains $rect $pad]} { return 0 }
      continue
    }
    foreach i {0 1 2 3} sign {-1 -1 1 1} {
      set amount [expr {$sign*([lindex $pad $i]-[lindex $rect $i])}]
      if {$amount <= 0} { continue }
      incr changed
      set growth [expr {(($amount+$step-1)/$step)*$step}]
      if {$growth > 2*[$layer getPitch] || [lindex $box $i] != [lindex $rect $i]} { return 0 }
      lset new $i [expr {[lindex $rect $i]+$sign*$growth}]
      lset delta $i [lindex $new $i]
      lset delta [expr {($i+2)%4}] [lindex $rect $i]
    }
    if {![contains $new $pad]} { return 0 }
  }
  if {$changed != 1 || ![free_end $block $delta $layer [list $stripe($lo) $stripe($hi)]]} { return 0 }
  set w $owner($tag)
  if {[odb::dbSBox_create $w $layer {*}$new STRIPE] eq "NULL" ||
      [odb::dbSBox_create $w $via $x $y STRIPE] eq "NULL"} { return 0 }
  odb::dbSBox_destroy $stripe($tag)
  puts "PDN extended $name $tag $old -> $new, [$via getName] at $x $y DBU"
  return 1
}

proc pin3d_pdn::generate {tier taps args} {
  variable trims
  cut_tsv_rows $tier $taps
  set path [file join $::env(REPORTS_DIR) pdn_3d.${tier}.failed_vias.rpt]
  file delete -force $path
  set mode {}
  if {[dict exists $trims $tier]} { lassign [dict get $trims $tier] mode targets }
  set obs {}
  try {
    if {$mode eq "clip"} {
      foreach failure $targets {
        set layer [short_end $failure]
        if {$layer eq ""} { continue }
        set rect [lindex $failure 1]
        lappend obs [odb::dbObstruction_create [ord::get_db_block] $layer {*}$rect]
        puts "PDN clipping $tier [$layer getName] at $rect DBU"
      }
    }
    pdngen {*}$args -failed_via_report $path
  } finally {
    foreach ob $obs { odb::dbObstruction_destroy $ob }
  }
  if {![file isfile $path]} { return }
  set failures [failed_intersections $path]
  if {[llength $failures]} {
    foreach failure $failures {
      if {$mode ne "extend" || $failure ni $targets || ![extend_end $failure]} {
        error "3D PDN via Build failure; see $path"
      }
    }
    file rename $path [file rootname $path].repaired.rpt
  } else {
    file delete $path
  }
}

# One pass over each finished special net supplies the landing check,
# interface intersections and exact metal polygons for the short check.
# Skip individual cut boxes. The metal pads of a via master are shared.
proc pin3d_pdn::index_pg {net p} {
  set landing [dict get $p landing]
  set feed [dict get $p feed]
  lassign [dict get $p faces] bottom top
  set stripes [dict create $feed {} $bottom {} $top {}]
  set contacts {}
  set shapes {}
  set bonds 0
  foreach swire [$net getSWires] {
    foreach wire [$swire getWires] {
      if {![$wire isVia]} {
        set layer [[$wire getTechLayer] getName]
        set rect [rectangle $wire]
        if {[dict exists $stripes $layer]} { dict lappend stripes $layer $rect }
        dict lappend shapes $layer [odb::newSetFromRect {*}$rect]
        continue
      }
      set via [$wire getTechVia]
      if {$via eq "NULL"} { set via [$wire getBlockVia] }
      if {![info exists pads($via)]} {
        set pads($via) {}
        set bond($via) [expr {[$via getName] eq "hb_layer_0"}]
        foreach box [$via getBoxes] {
          set layer [$box getTechLayer]
          if {[$layer getType] eq "ROUTING"} {
            lappend pads($via) [list [$layer getName] {*}[rectangle $box]]
          }
        }
      }
      if {$bond($via)} { incr bonds }
      lassign [$wire getViaXY] x y
      set lo {}
      set hi {}
      foreach pad $pads($via) {
        lassign $pad layer lx ly ux uy
        set rect [list [expr {$x+$lx}] [expr {$y+$ly}] [expr {$x+$ux}] [expr {$y+$uy}]]
        dict lappend shapes $layer [odb::newSetFromRect {*}$rect]
        if {$layer eq $landing} { lappend lo $rect }
        if {$layer eq $feed} { lappend hi $rect }
      }
      if {[llength $lo] && [llength $hi]} { lappend contacts [list $lo $hi] }
    }
  }
  foreach iterm [$net getITerms] {
    if {![[$iterm getInst] isFixed]} { continue }
    foreach geometry [$iterm getGeometries] {
      lassign $geometry layer box
      dict lappend shapes [$layer getName] [odb::newSetFromRect {*}[rectangle $box]]
    }
  }
  set metal {}
  dict for {layer pieces} $shapes { dict set metal $layer [odb::orSets $pieces] }
  # Only accept a landing pad whose opposite pad meets a real feed stripe.
  set access {}
  foreach contact $contacts {
    lassign $contact lo hi
    if {[overlaps_any $hi [dict get $stripes $feed]]} { lappend access {*}$lo }
  }
  return [dict create metal $metal access $access bonds $bonds \
    lower [dict get $stripes $bottom] upper [dict get $stripes $top]]
}

proc pin3d_pdn::overlaps_any {left right} {
  foreach a $left {
    foreach b $right {
      if {[rectangles_overlap $a $b]} { return 1 }
    }
  }
  return 0
}

proc pin3d_pdn::check_access {taps index p} {
  set nets {}
  foreach inst $taps {
    set pin [lindex [$inst getITerms] 0]
    set net [[$pin getNet] getName]
    dict set nets $net 1
    set ports [$pin getGeometries]
    if {![llength $ports]} { error "Missing TSV landing on [$inst getName]" }
    foreach port $ports {
      lassign $port layer box
      if {[$layer getName] ne [dict get $p landing] ||
          ![overlaps_any [list [rectangle $box]] [dict get $index $net access]]} {
        error "TSV [$inst getName]: no physical [dict get $p landing]-to-[dict get $p feed] connection for port [rectangle $box]"
      }
    }
  }
  if {![dict exists $nets BOT_VDD] || ![dict exists $nets BOT_VSS]} {
    error "3D PDN requires at least one VDD TSV and one VSS TSV"
  }
}

# Build all legal HBTs once. Every pad must fit in the same-net polygons.
proc pin3d_pdn::insert_hbts {index} {
  set p [profile]
  lassign [dict get $p faces] bottom top
  set tech [ord::get_db_tech]
  set via [$tech findVia hb_layer_0]
  set grid [$tech getManufacturingGrid]
  set pitch [expr {[[$tech findLayer hb_layer] getWidth] + [[$tech findLayer hb_layer] getSpacing]}]
  set occupied [dict create]
  set counts {}
  foreach net_name {BOT_VDD BOT_VSS} {
    set net [[ord::get_db_block] findNet $net_name]
    set lower [dict get $index $net_name lower]
    set upper [dict get $index $net_name upper]
    set swire [odb::dbSWire_create $net ROUTED]
    set count 0
    foreach a $lower {
      foreach b $upper {
        if {![rectangles_overlap $a $b]} { continue }
        lassign $a ax ay ax2 ay2
        lassign $b bx by bx2 by2
        set x [expr {((max($ax,$bx) + min($ax2,$bx2)) / 2 / $grid) * $grid}]
        set y [expr {((max($ay,$by) + min($ay2,$by2)) / 2 / $grid) * $grid}]
        set fits 1
        foreach box [$via getBoxes] {
          set layer [[$box getTechLayer] getName]
          if {$layer ne $bottom && $layer ne $top} { continue }
          set rect [list [expr {$x + [$box xMin]}] [expr {$y + [$box yMin]}] \
            [expr {$x + [$box xMax]}] [expr {$y + [$box yMax]}]]
          if {![contains [expr {$layer eq $bottom ? $a : $b}] $rect]} { set fits 0; break }
        }
        if {!$fits} { continue }
        set ix [expr {$x / $pitch}]; set iy [expr {$y / $pitch}]
        set clear 1
        for {set dx -1} {$dx <= 1} {incr dx} {
          for {set dy -1} {$dy <= 1} {incr dy} {
            set key [list [expr {$ix+$dx}] [expr {$iy+$dy}]]
            if {![dict exists $occupied $key]} { continue }
            foreach point [dict get $occupied $key] {
              lassign $point px py
              if {abs($px-$x) < $pitch && abs($py-$y) < $pitch} { set clear 0 }
            }
          }
        }
        if {!$clear} { continue }
        dict lappend occupied [list $ix $iy] [list $x $y]
        if {[odb::dbSBox_create $swire $via $x $y STRIPE] eq "NULL"} { error "Failed to create HBT" }
        incr count
      }
    }
    dict set counts $net_name $count
    if {$count == 0} { error "No legal $net_name HBT intersections" }
  }
  return $counts
}

# Check the actual connected components, including islands with internal
# vias and stripes joined laterally. Counting vias on a stripe misses both.
# The TSV access check anchors each supplied net to its physical mesh.
proc pin3d_pdn::check_floating_stripes {stage} {
  set prefix [expr {$stage eq "bottom" ? "pdn_3d.bottom" : "pdn_3d"}]
  set failures {}
  foreach net {BOT_VDD BOT_VSS} {
    set path [file join $::env(REPORTS_DIR) ${prefix}.${net}.connectivity.rpt]
    # PSM writes layer and location markers only on a failed check.
    file delete -force $path
    if {[catch {
      check_power_grid -net $net -floorplanning -dont_require_terminals -error_file $path
    } message]} {
      if {[file exists $path]} { append message " (see $path)" }
      lappend failures "$net: $message"
    }
  }
  if {[llength $failures]} {
    error "Floating stripe or disconnected $stage PDN: [join $failures {, }]"
  }
}

proc pin3d_pdn::validate {taps {create 0}} {
  set p [profile]
  lassign [pg_pins verify] pins macros
  set index {}
  foreach name {BOT_VDD BOT_VSS} {
    dict set index $name [index_pg [[ord::get_db_block] findNet $name] $p]
    dict set counts $name [dict get $index $name bonds]
  }
  check_access $taps $index $p
  dict for {layer power} [dict get $index BOT_VDD metal] {
    if {![dict exists $index BOT_VSS metal $layer]} { continue }
    set ground [dict get $index BOT_VSS metal $layer]
    set overlap [odb::getRectangles [odb::andSet $power $ground]]
    if {[llength $overlap]} { error "3D PG short on $layer at [rectangle [lindex $overlap 0]] DBU" }
  }
  if {$create} { set counts [insert_hbts $index] }
  check_floating_stripes complete
  foreach name {BOT_VDD BOT_VSS} {
    if {![dict get $counts $name]} { error "Missing $name HBTs" }
  }
  if {$create || ([info exists ::env(PDN_STEP)] && $::env(PDN_STEP) eq "finish")} {
    set f [open [file join $::env(REPORTS_DIR) pdn_3d.summary.rpt] w]
    puts $f "platform $::env(PLATFORM)\nconnectivity PASS\npg_overlap PASS\nfloating_stripes 0"
    puts $f "tsvs [llength $taps]\nmacros $macros\npg_pin_binding PASS\npg_pins $pins"
    dict for {name count} $counts { puts $f "net $name hbts $count" }
    close $f
  }
}

# Placement, routing pressure and actual load power for each trial.

proc pin3d_pdn::lines {path} {
  set f [open $path]
  try { return [split [string trim [read $f]] "\n"] } finally { close $f }
}

# Apply exactly the same HBT selection to the GRT trial and the floorplan.
proc pin3d_pdn::retain_bonds {path} {
  set keep {}
  foreach key [lines $path] { dict set keep $key 1 }
  if {![dict size $keep]} { error "Empty power HBT selection" }
  foreach net {BOT_VDD BOT_VSS} {
    foreach sw [[[ord::get_db_block] findNet $net] getSWires] {
      foreach wire [$sw getWires] {
        if {![$wire isVia]} { continue }
        set via [$wire getTechVia]
        if {$via eq "NULL" || [$via getName] ne "hb_layer_0"} { continue }
        set key [list $net {*}[$wire getViaXY]]
        if {[dict exists $keep $key]} {
          dict unset keep $key
        } else {
          odb::dbSBox_destroy $wire
        }
      }
    }
  }
  if {[dict size $keep]} { error "Unmatched power HBT in $path" }
}

# Local FastRoute snapshot. Use the same SDC, activity and first reporting
# corner as TaiWei. Primary-input drivers are external to the two dies.
proc pin3d_pdn::measure {dir sites} {
  source $::env(OPENROAD_SCRIPTS_DIR)/final_util.tcl
  set base $::env(RESULTS_DIR)/3_legalize
  load_design $base.odb $base.sdc "PDN trial"
  pg_pins verify
  if {[file exists $dir/keep.sites]} { retain_bonds $dir/keep.sites }
  if {![llength [all_clocks]]} { error "PDN trial requires a clock" }
  source $::env(FASTROUTE_TCL)
  # Routing demand is a FastRoute estimate. Mirrored M1 pins must be visible
  # to GRT but M1_m contributes no through-routing capacity. The production
  # routing stage still performs its own pin access and DRC.
  if {[_get PDN_GRT_COMPAT 1]} {
    set_global_routing_layer_adjustment M1_m 1.0
  } else {
    pin_access
  }
  set opts [global_route_args]
  if {"-allow_congestion" ni $opts} { lappend opts -allow_congestion }
  global_route {*}$opts
  estimate_parasitics -global_routing
  _configure_openroad_power_activity_for_eval
  set scene [lindex [_get CORNERS [sta::cmd_scene]] 0]
  lassign [sta::design_power $scene] _ _ _ subtotal
  set sum 0.0
  set f [open $dir/power.tsv w]
  foreach cell [get_cells -hierarchical *] {
    set inst [sta::sta_to_db_inst $cell]
    if {$inst eq "NULL" || [string match PIN3D_TSV_* [[$inst getMaster] getName]]} { continue }
    set watts [lindex [sta::instance_power $cell $scene] 3]
    set sum [expr {$sum+$watts}]
    puts $f [join [list [$inst getName] $watts [pin3d_pdn_macro_tier_of_inst $inst] [[$inst getMaster] isBlock]] "\t"]
  }
  close $f
  if {$subtotal <= 0 || abs($sum-$subtotal) > 1e-4*$subtotal} { error "PG power coverage $sum vs STA $subtotal" }
  # The grid already includes PDN reservations. Sample pressure only on the
  # affected layers, without charging the same tracks twice.
  set tech [ord::get_db_tech]
  set block [ord::get_db_block]
  set grid [$block getGCellGrid]
  set layers {}
  set last [string range [dict get [profile] landing] 1 end]
  for {set i 2} {$i <= $last} {incr i} {
    lappend layers [$tech findLayer M$i]
  }
  set f [open $dir/pressure w]
  set half [ord::microns_to_dbu 1.5]
  foreach site $sites {
    lassign $site net x y
    set risk 0.0
    set n 0
    for {set i [$grid getXIdx [expr {$x-$half}]]} {$i <= [$grid getXIdx [expr {$x+$half}]]} {incr i} {
      for {set j [$grid getYIdx [expr {$y-$half}]]} {$j <= [$grid getYIdx [expr {$y+$half}]]} {incr j} {
        foreach layer $layers {
          set cap [$grid getCapacity $layer $i $j]
          set use [$grid getUsage $layer $i $j]
          if {$cap > 0 || $use > 0} {
            set risk [expr {$risk+($use/max(1.0,$cap))**2}]
            incr n
          }
        }
      }
    }
    puts $f [list {*}$site [expr {$risk/max(1,$n)}]]
  }
  close $f
  if {[_get PDN_RANK 1]} { write_global_route_segments $dir/routes.seg }
}

# A failed trial leaves the original macro placement untouched.
proc pin3d_pdn::child {dir layout script {input {}} args} {
  set tcl $::env(OPENROAD_SCRIPTS_DIR)
  # Private measurement settings are identical on all three stacks. Do not
  # inherit final-router options (e.g. -gcell_size on research builds).
  set cmd [list env RESULTS_DIR=$layout REPORTS_DIR=$dir OBJECTS_DIR=$dir LOG_DIR=$dir \
    MAX_ROUTING_LAYER=M1_m PIN3D_GP_TIMING_DRIVEN=0 TIMING_DRIVEN_ROUTING=0 \
    {GLOBAL_ROUTE_ARGS=-verbose -congestion_iterations 3 -critical_nets_percentage 0} OUTER_ITERATIONS=1 \
    PDN_SEARCH=0 SKIP_REPORT_METRICS=1 SKIP_STAGE_IMAGES=1 \
    WRITE_CHECKPOINT_MANIFEST=0 PIN3D_METRIC_REPORT_MODE=off {*}$args \
    $::env(OPENROAD_EXE) -no_init -threads [_get NUM_CORES 1] -exit]
  if {[file extension $script] eq ".py"} {
    variable common_dir
    set tcl $common_dir
    lappend cmd -python
  }
  set log $dir/[file rootname $script].log
  if {"PDN_STEP=measure" in $args} { set log $dir/grt.log }
  if {[catch {exec {*}$cmd $tcl/$script << $input >$log 2>@1} why opts]} {
    if {[lindex [dict get $opts -errorcode] 0] ne "CHILDSTATUS"} {
      error "$script failed ($why), see $log"
    }
    set f [open $log]
    seek $f [expr {max(0,[file size $log]-2400)}]
    set tail [read $f]
    close $f
    if {"PDN_STEP=trial" in $args && [string first "3D PDN via Build failure" $tail] >= 0} {
      # Read the actual PDNGEN marker, even if the log ends in a long trace.
      foreach tier {bottom upper} {
        set path $dir/pdn_3d.$tier.failed_vias.rpt
        if {![file isfile $path]} { continue }
        set failures [failed_intersections $path]
        if {[llength $failures]} {
          lassign [lindex $failures 0] net box lo hi
          return -code error -errorcode [list PDN BUILD $tier $failures] \
            "$tier $net $lo->$hi via Build at $box DBU"
        }
      }
    }
    if {[regexp {DPL-0036|GPL-0301|PDN-0179|PDN-0233|No legal .* HBT intersections|Missing BOT_.* HBTs|Floating stripe or disconnected|3D PG short|no physical .*connection for port|PSM-0069} $tail]} {
      return -code error -errorcode {PDN ILLEGAL} "Rejected physical trial, see $log"
    }
    error "$script failed ($why), see $log\n$tail"
  }
}

proc pin3d_pdn::build_grid {dir taps} {
  file mkdir $dir
  variable site_ids
  variable trims
  set ids [lmap tap $taps {dict get $site_ids $tap}]
  set src $::env(RESULTS_DIR)
  set stem [_get ORD_PARTITION_INPUT 2_3_physical_synth]
  set inputs {2_5_place_macro_bottom.def 2_5_place_macro_bottom.sdc 1_synth.sdc}
  # Mixed-technology remapping can add inverters without a 2D counterpart.
  # Use TaiWei's standalone GPL initialization on the private 3D checkpoint.
  if {[_get PDN_SEARCH 0] && [dict get [profile] use_2d_seed]} {
    if {[file exists $src/$stem.incomplete]} { error "Incomplete placement seed $stem" }
    lappend inputs $stem.odb $stem.def
  }
  foreach file $inputs {
    if {[file isfile $src/$file] && ![file exists $src/$file.stale]} {
      file link -symbolic $dir/$file [file normalize $src/$file]
    }
  }
  child $dir $dir pdn_3d.tcl [list $ids $trims] PDN_STEP=trial
}

proc pin3d_pdn::place {dir} {
  child $dir $dir global_place_3d.tcl
  child $dir $dir legalize_3d.tcl
}

proc pin3d_pdn::evaluate {dir layout snapshot rank} {
  # Cache only measured power and congestion. Every trial re-solves its
  # actual grid, including the new positions of the load terminals.
  variable site_ids
  variable metrics
  file mkdir $dir
  if {$snapshot eq $dir} {
    child $dir $layout pdn_3d.tcl [dict keys $site_ids] PDN_STEP=measure PDN_RANK=$rank
  }
  set p [profile]
  set model [list [dict get $p resistance] [dict get $p landing] [dict get $p feed] \
    {*}[dict get $p faces] [dict get $p tile]]
  child $dir $layout pdn_sensitivity.py {} PDN_MODEL=$model PDN_SNAPSHOT=$snapshot PDN_RANK=$rank
  set metrics($dir) [lindex [lines $dir/metrics] 0]
  file delete $dir/metrics
  return [lindex $metrics($dir) 0]
}

# Approximate decrease in J = L12 + weight * occupied routing resources.
# Rank feasible removals by the least net harm. Both denominators stay fixed.
proc pin3d_pdn::order {dir action} {
  variable counts
  set weight [_get PDN_ROUTE_WEIGHT 0.001]
  set rows {}
  foreach row [lines $dir/slopes] {
    lassign $row kind net x y loss pressure
    if {$action ne $kind} { continue }
    set cost [expr {$weight*(1+$pressure)/[dict get $counts $kind]}]
    set gain [expr {$action eq "add" ? $loss-$cost : $cost-$loss}]
    lappend rows [list $gain [list $net $x $y] $loss $cost]
  }
  return [lsort -real -decreasing -index 0 $rows]
}

proc pin3d_pdn::pair {dir taps action seen} {
  if {$action eq "remove" && [llength $taps] <= 2} { return {} }
  set list(BOT_VDD) {}
  set list(BOT_VSS) {}
  foreach row [order $dir $action] {
    lappend list([lindex $row 1 0]) $row
  }
  set best -Inf
  set chosen {}
  foreach plus $list(BOT_VDD) {
    foreach minus $list(BOT_VSS) {
      set gain [expr {[lindex $plus 0]+[lindex $minus 0]}]
      if {$gain <= $best} { break }
      set pair [list [lindex $plus 1] [lindex $minus 1]]
      if {$action eq "add"} {
        set trial [concat $taps $pair]
      } else {
        set trial [lmap s $taps { if {$s in $pair} {continue}; set s }]
      }
      set trial [lsort $trial]
      if {[dict exists $seen $trial]} { continue }
      set chosen [list $trial $pair $gain]
      set best $gain
      break
    }
  }
  return $chosen
}

# Rebuild the same candidate on its clean checkpoint for each geometry
# attempt. A failed clip must not affect the extension or the next candidate.
proc pin3d_pdn::try_stripes {dir taps action counter retries} {
  upvar 1 $counter attempt
  variable trims
  set trims {}
  set marker {}
  set tier {}
  while {$attempt <= $retries} {
    set next {}
    try {
      build_grid $dir $taps
      if {$attempt} { puts "PDN [file tail $dir] recovered after $attempt rejected grids" }
      return [list 1 {}]
    } trap {PDN BUILD} {msg opts} {
      lassign [dict get $opts -errorcode] _ _ tier failures
      if {![dict exists $trims $tier]} {
        set marker [lindex $failures 0]
        set next clip
      }
    } trap {PDN ILLEGAL} msg {
      if {$action eq "seed" && !$attempt} { error $msg }
    }
    file rename $dir $dir.rejected$attempt
    puts "PDN $action rejected: $msg (see $dir.rejected$attempt)"
    incr attempt
    if {$next eq ""} {
      if {$tier eq "" || [lindex [dict get $trims $tier] 0] ne "clip"} { break }
      set failures [lindex [dict get $trims $tier] 1]
      set next extend
    }
    dict set trims $tier [list $next $failures]
    if {$attempt <= $retries} { puts "PDN retry $next on $tier with unchanged TSVs" }
  }
  return [list 0 $marker]
}

# Estimate the channel needed by a repair strap from the actual layer spacing
# and via pads. PDNGEN may resize a strap, so this is a preference, not a veto.
proc pin3d_pdn::repair_moves {taps movable marker} {
  variable site_ids
  variable macro_boxes
  lassign $marker net box lo hi
  lassign $box l b r t
  set tech [ord::get_db_tech]
  set gap [expr {2*max([[$tech findLayer $lo] getSpacing],[[$tech findLayer $hi] getSpacing])}]
  foreach via [$tech getVias] {
    if {[[$via getBottomLayer] getName] ne $lo || [[$via getTopLayer] getName] ne $hi} { continue }
    set pad [$via getBBox]
    incr gap [expr {max([$pad xMax]-[$pad xMin],[$pad yMax]-[$pad yMin])}]
    break
  }
  set step [ord::microns_to_dbu [dict get [profile] step]]
  set half [ord::microns_to_dbu 1.5]
  set obstacles $macro_boxes
  foreach tap $taps {
    lassign $tap rail x y
    lappend obstacles [list [expr {$x-$half}] [expr {$y-$half}] [expr {$x+$half}] [expr {$y+$half}]]
  }
  set moves {}
  foreach old $movable {
    lassign $old rail x y
    set dx [expr {abs($x-($l+$r)/2)}]
    set dy [expr {$y-($b+$t)/2}]
    # Try the nearest rail of the reported polarity first, moving away
    # from the marker along the feed. A neighbouring rail can also clip it.
    foreach offset {-1 1 -2 2} {
      set ny [expr {$y+$offset*$step}]
      set new [list $rail $x $ny]
      if {![dict exists $site_ids $new] || $new in $taps} { continue }
      set cost [expr {$dx+abs($dy)+abs($offset)*$step
                      +($rail ne $net)*$step/2+($offset*$dy<0)*$step/4}]
      foreach rect $obstacles {
        lassign $rect x0 y0 x1 y1
        set space [expr {max($x0-$x,$x-$x1,$y0-$ny,$ny-$y1)-$half}]
        if {$space < $gap} { incr cost $step }
      }
      lappend moves [list $cost $old $new]
    }
  }
  return [lsort -integer -index 0 $moves]
}

# A geometry rejection costs no placement, FastRoute or IR iteration. Always
# restart at the unchanged macro DEF. Remember combinations, never ban a site.
proc pin3d_pdn::legal_grid {dir taps action seen_var {layout {}}} {
  upvar 1 $seen_var seen
  set retries 8
  set attempt 0
  set queue {}
  if {$action eq "seed"} { lappend queue [list $taps {} 0] }
  set markers {}
  while {$attempt <= $retries} {
    while {[llength $queue] && [dict exists $seen [lindex $queue 0 0]]} {
      set queue [lrange $queue 1 end]
    }
    if {![llength $queue]} {
      if {$action eq "seed"} { break }
      set move [pair $layout $taps $action $seen]
      if {![llength $move]} { break }
      lappend queue $move
      set markers {}
    }
    lassign [lindex $queue 0] next edits gain
    set queue [lrange $queue 1 end]
    dict set seen $next 1
    lassign [try_stripes $dir $next $action attempt $retries] valid marker
    if {$valid} { return [list $next $edits $gain] }
    # A failed deletion may only select another pair. Never move a retained TSV.
    if {$action eq "remove" || $marker eq "" || [dict exists $markers $marker]} { continue }
    dict set markers $marker 1
    set movable [expr {$action eq "seed" ? $next : $edits}]
    if {$action eq "add" && ![info exists score]} {
      foreach row [order $layout add] { dict set score [lindex $row 1] [lindex $row 0] }
    }
    set alternatives {}
    foreach move [repair_moves $next $movable $marker] {
      lassign $move cost old new
      set alt $next
      lset alt [lsearch -exact $next $old] $new
      set alt [lsort $alt]
      if {[dict exists $seen $alt]} { continue }
      set pair $edits
      set value $gain
      if {$action eq "add"} {
        if {![dict exists $score $new]} { continue }
        lset pair [lsearch -exact $edits $old] $new
        set value [expr {$gain-[dict get $score $old]+[dict get $score $new]}]
      }
      lappend alternatives [list $alt $pair $value]
      if {[llength $alternatives] >= ($action eq "seed" ? $retries : 2)} { break }
    }
    set queue [concat $alternatives $queue]
  }
  if {$action eq "seed"} { error "No legal initial PDN after $attempt attempts (see $dir.rejected*)" }
  return {}
}

proc pin3d_pdn::record {dir action status {gain 0} {change {}}} {
  variable work
  variable metrics
  set f [open $work/history.tsv a]
  puts $f [join [list [file tail $dir] $action $status {*}$metrics($dir) $gain $change] "\t"]
  close $f
  lassign $metrics($dir) peak norm tsv hbt
  puts [format "PDN %s %s %s TSV=%d HBT=%d IR=%.4f%%" [file tail $dir] $action $status $tsv $hbt [expr {100*$peak}]]
}

# Publish the validated pre-GPL files, never the analytical 3_legalize DB.
# The DEF only needs editing when the verified HBT subset differs.
proc pin3d_pdn::publish {layout {keep {}}} {
  variable work
  set grid $layout
  set report $layout
  if {$keep ne "" || [pin3d_stage_images_enabled]} {
    set report $work/finish
    file mkdir $report/images
    child $report $layout pdn_3d.tcl $keep PDN_STEP=finish SKIP_STAGE_IMAGES=[_get SKIP_STAGE_IMAGES 0]
    if {$keep ne ""} { set grid $report }
    foreach path [glob -nocomplain $report/images/*.webp] {
      file mkdir $::env(REPORTS_DIR)/images
      file copy -force $path $::env(REPORTS_DIR)/images
    }
  }
  foreach ext {v sdc} { file copy -force $layout/2_floorplan.$ext $::env(RESULTS_DIR) }
  file copy -force $grid/2_floorplan.def $::env(RESULTS_DIR)
  file copy -force $report/pdn_3d.summary.rpt $::env(REPORTS_DIR)
}

proc pin3d_pdn::search {root sites taps} {
  variable work
  variable counts
  variable site_ids
  variable metrics
  array unset metrics
  set site_ids {}
  foreach site $sites { dict set site_ids $site [dict size $site_ids] }
  set work $root
  file mkdir $work
  set seen {}
  set layout $work/initial
  if {![_get PDN_SEARCH 0]} {
    legal_grid $layout $taps seed seen
    publish $layout
    return
  }
  set target [_get PDN_IR_TARGET 0.055]
  set guard [_get PDN_TSV_TARGET 0.05]
  set limit [_get PDN_TSV_ITERS 3]
  set hlimit [_get PDN_HBT_ITERS 3]
  if {!($guard > 0 && $guard <= $target && $target < 1) || $limit < 0 || $hlimit < 0} {
    error "Invalid PDN targets or iteration limits"
  }
  set f [open $work/history.tsv w]
  puts $f "trial\taction\tstatus\tpeak\tL12\ttsv\thbt\tpower_W\tmacro_W\tbottom\tupper\tgain\tedits"
  close $f
  lassign [legal_grid $layout $taps seed seen] taps
  place $layout
  set peak [evaluate $layout $layout $layout [expr {$limit > 0 || $hlimit > 0}]]
  record $layout seed measured
  set nt [llength $taps]
  set counts [dict create add $nt remove $nt hbt [lindex $metrics($layout) 3]]
  set snapshot $layout
  for {set i 1} {$i <= $limit} {incr i} {
    set action [expr {$peak > $guard ? "add" : "remove"}]
    set dir $work/tsv$i
    set move [legal_grid $dir $taps $action seen $layout]
    if {![llength $move]} { puts "PDN no legal TSV edit within retry budget"; break }
    lassign $move next edits gain
    try {
      place $dir
      set route [expr {$i == $limit ? $dir : $snapshot}]
      set trial [evaluate $dir $dir $route 1]
    } trap {PDN ILLEGAL} msg { puts $msg; continue }
    if {($action eq "add" && $trial >= $peak) || ($action eq "remove" && $trial > $guard)} {
      record $dir $action rejected $gain $edits
      continue
    }
    record $dir $action accepted $gain $edits
    set peak $trial
    set taps $next
    set layout $dir
    if {$route eq $dir} {
      set snapshot $dir
    }
  }
  if {$layout ne $snapshot} {
    # Re-evaluate the selected placement with current guides and activity.
    set check $work/tsv_grt
    set new [evaluate $check $layout $check 1]
    set seed_peak [lindex $metrics($snapshot) 0]
    if {$new <= $guard || $new < $seed_peak} {
      record $check refresh accepted
      set snapshot $check
      set peak $new
    } else {
      record $check refresh rejected
      set layout $snapshot
      set peak $seed_peak
    }
  }
  set chosen $snapshot
  if {$peak <= $target && $hlimit} {
    set chosen [trim_bonds $snapshot $layout $peak $target $hlimit]
  }
  if {$chosen eq $snapshot} {
    publish $layout
  } else {
    try {
      publish $layout $chosen/keep.sites
    } trap {PDN ILLEGAL} msg {
      puts "PDN $msg. Restoring the verified full-HBT grid."
      set chosen $snapshot
      publish $layout
    }
  }
  set peak [lindex $metrics($chosen) 0]
  set status [expr {$peak <= $target ? "PASS" : "UNMET"}]
  # Only the baseline and the verified winner need per-instance maps.
  foreach dir [array names metrics] {
    if {$dir ne "$work/initial" && $dir ne $chosen} { file delete $dir/loads.tsv }
  }
  set f [open $work/selected.rpt w]
  puts $f "layout [file tail $layout]\nevaluation [file tail $chosen]\npeak $peak\ntarget $target\nstatus $status"
  close $f
  set f [open $::env(REPORTS_DIR)/pdn_3d.summary.rpt a]
  foreach entry [lines $work/selected.rpt] { puts $f "ir_$entry" }
  close $f
}

# Remove low-contribution HBTs until the available IR margin runs out.
# Separate simultaneous edits spatially. On failure bisect down to one bond.
proc pin3d_pdn::trim_bonds {snapshot layout peak target limit} {
  variable work
  set current $snapshot
  set cap Inf
  set blocked {}
  set spacing [ord::microns_to_dbu [dict get [profile] tile]]
  set history {}
  for {set i 1} {$i <= $limit} {incr i} {
    set rows [order $current hbt]
    set keep {}
    set remaining [dict create BOT_VDD 0 BOT_VSS 0]
    foreach row $rows {
      set key [lindex $row 1]
      dict set keep $key 1
      dict incr remaining [lindex $key 0]
    }
    set gain 0.0
    set budget [expr {($target-$peak)*0.25}]
    set cut {}
    foreach row $rows {
      lassign $row score key harm
      lassign $key net x y
      if {[dict get $remaining $net] <= 1 || $key in $blocked} { continue }
      if {[llength $cut] >= $cap} { break }
      if {[llength $cut] && $harm > $budget} { continue }
      set near 0
      foreach prev $cut {
        lassign $prev rail u v
        if {$rail eq $net && abs($u-$x) <= $spacing && abs($v-$y) <= $spacing} {
          set near 1
          break
        }
      }
      if {$near} { continue }
      dict unset keep $key
      dict incr remaining $net -1
      set gain [expr {$gain+$score}]
      set budget [expr {$budget-max(0,$harm)}]
      lappend cut $key
    }
    set n [llength $cut]
    if {!$n} { puts "PDN no remaining removable HBT"; break }
    set dir $work/hbt$i
    file mkdir $dir
    set f [open $dir/keep.sites w]
    puts $f [join [lsort [dict keys $keep]] "\n"]
    close $f
    try {
      set trial [evaluate $dir $layout $snapshot [expr {$i < $limit}]]
    } trap {PDN ILLEGAL} msg { puts $msg; set trial Inf }
    if {$trial > $target} {
      if {$trial < Inf} { record $dir trim rejected $gain $n }
      if {$n == 1} { lappend blocked [lindex $cut 0] }
      set cap [expr {max(1,$n/2)}]
    } else {
      record $dir trim accepted $gain $n
      lappend history $dir
      set peak $trial
      set current $dir
      set blocked {}
      set cap Inf
    }
  }
  foreach candidate [lreverse $history] {
    set final $work/[file tail $candidate]_grt
    file mkdir $final
    file copy $candidate/keep.sites $final/keep.sites
    set trial [evaluate $final $layout $final 0]
    if {$trial <= $target} {
      record $final verify accepted
      return $final
    }
    record $final verify rejected
  }
  return $snapshot
}
