# ============================================================
# tier_partition_helpers.tcl
# Shared input checks, HB budget, sweep points and scoring for TritonPart.
# The stage scripts own checkpoint I/O, solver calls and publication.
# ============================================================
proc _ts {} { return [clock format [clock seconds] -format "%Y-%m-%d %H:%M:%S"] }

proc partition_write {path text} {
  set fh [open $path w]
  try { puts $fh $text } finally { close $fh }
}

# Reject non-finite values before they reach a DB query or a solver run.
proc partition_number {name value} {
  if {[catch {expr {double($value)}} number] || abs($number) == Inf} {
    error "$name must be a finite number, got '$value'"
  }
  return $number
}

proc partition_integer {name fallback minimum} {
  set value [_get $name $fallback]
  if {![string is integer -strict $value] || $value < $minimum} {
    error "$name must be an integer >= $minimum, got '$value'"
  }
  return $value
}

# One queue entry per balance point. Worker zero also runs the solver.
proc partition_job_plan {point_count} {
  set cores [partition_integer NUM_CORES 1 1]
  set requested [partition_integer PAR_JOBS 2 1]
  set jobs [expr {min($requested, $point_count, $cores)}]
  return [dict create jobs $jobs threads_per_job [expr {$cores / $jobs}]]
}

proc partition_seed {} {
  set seed [partition_integer PAR_SEED 1 0]
  if {$seed > 2147483647} { error "PAR_SEED exceeds signed 32-bit integers" }
  return $seed
}

proc partition_validate_solver_args {options} {
  if {[llength $options] % 2} {
    error "TIER_PARTITION_ARGS expects option/value pairs"
  }
  # OpenSTA accepts abbreviations. Keep the plan and the executed command in sync.
  foreach {key value} $options {
    if {![string match -* $key]} { error "Expected a TritonPart option, got '$key'" }
    foreach reserved {-num_parts -balance_constraint -base_balance -seed -solution_file -timing_aware_flag} {
      if {[string first $key $reserved] == 0} {
        error "TIER_PARTITION_ARGS cannot override the stage option $reserved"
      }
    }
  }
}

# The input ODB is 2D. Bond geometry belongs to the destination stack,
# so read the same effective values as ord-show-config, never the 2D LEF.
proc partition_hb_geometry {} {
  set width [partition_number HB_LAYER_WIDTH_UM [_get HB_LAYER_WIDTH_UM 0.5]]
  set spacing [partition_number HB_LAYER_SPACING_UM [_get HB_LAYER_SPACING_UM 0.5]]
  set density [partition_number HB_VIA_DENSITY [_get HB_VIA_DENSITY 0.5]]
  if {$width <= 0 || $spacing < 0} {
    error "HB_LAYER_WIDTH_UM must be positive and HB_LAYER_SPACING_UM nonnegative"
  }
  if {$density < 0 || $density > 1} { error "HB_VIA_DENSITY must be between 0 and 1" }
  return [dict create partition_tech_file [_get PARTITION_TECH_FILE] \
    hb_layer [_get HB_CUT_LAYER hb_layer] hb_width_um $width hb_spacing_um $spacing \
    hb_pitch_um [expr {$width + $spacing}] hb_via_density $density \
    cuts_per_net [partition_integer CUTS_PER_NET 1 1] tol [partition_integer CUT_TOL 0 0]]
}

# This area-based upper bound does not model obstructions or routability.
proc partition_cut_budget {geometry die_area} {
  if {$die_area <= 0} { error "Expected a positive 2D die area, got $die_area" }
  set pitch [dict get $geometry hb_pitch_um]
  set grid [expr {wide(floor($die_area / ($pitch * $pitch)))}]
  set maximum [expr {wide(floor($grid * [dict get $geometry hb_via_density]))}]
  set target [expr {$maximum / [dict get $geometry cuts_per_net]}]
  return [dict merge $geometry [dict create die_area_um2 $die_area grid $grid \
    max_hb_cuts $maximum target $target]]
}

proc partition_log_budget {budget} {
  dict with budget {
    if {$partition_tech_file eq ""} { set partition_tech_file "external platform or flow defaults" }
    puts "INFO: Partition defaults=$partition_tech_file"
    puts [format {INFO %s: HB layer=%s width=%.6gum spacing=%.6gum (pitch=%.6gum) density=%.6g cuts_per_net=%d tol=%d} \
      [_ts] $hb_layer $hb_width_um $hb_spacing_um $hb_pitch_um $hb_via_density $cuts_per_net $tol]
    puts [format {STAT %s: grid=%d max_hb_cuts=%d => CUT_NET_BUDGET(target)=%d} \
      [_ts] $grid $max_hb_cuts $target]
  }
}

# Include both endpoints. Candidate filenames and BB solver inputs use six
# decimal places. Reject collisions before an earlier result can be overwritten.
proc partition_range {lo hi count} {
  if {$hi <= $lo || $count < 2} { error "Invalid sweep: $count points from $lo to $hi" }
  set step [expr {($hi - $lo) / double($count - 1)}]
  set values {}
  for {set i 0} {$i < $count - 1} {incr i} {
    lappend values [expr {$lo + $i * $step}]
  }
  lappend values $hi
  return $values
}

proc partition_ub_bounds {} {
  set lo [partition_number PAR_BAL_LO [_get PAR_BAL_LO 1.0]]
  set hi [partition_number PAR_BAL_HI [_get PAR_BAL_HI 6.0]]
  if {$lo < 0 || $hi < 0} { error "PAR_BAL_LO and PAR_BAL_HI must be nonnegative" }
  return [lsort -real [list $lo $hi]]
}

proc partition_ub_points {lo hi count} {
  set points {}
  foreach ub [partition_range $lo $hi $count] {
    set tag [format "ub%.6f" $ub]
    if {[dict exists $points $tag]} { error "Duplicate UB point $tag at six decimals" }
    dict set points $tag [dict create tag $tag ub $ub base_balance {0.500000 0.500000}]
  }
  return [dict values $points]
}

proc partition_bb_points {target lo hi count ub} {
  if {[llength $target] != 2} { error "PAR_SCALE_FACTOR needs exactly two area fractions" }
  lassign [lmap v $target { partition_number PAR_SCALE_FACTOR $v }] a b
  if {$a <= 0 || $b <= 0 || abs($a + $b - 1.0) > 1e-6} {
    error "PAR_SCALE_FACTOR needs two positive fractions summing to 1"
  }
  if {$ub < 0} { error "PAR_BB_UB must be nonnegative" }
  set points {}
  foreach delta [partition_range $lo $hi $count] {
    set x [expr {$a + $delta}]
    set y [expr {$b - $delta}]
    set left [format %.6f [expr {$x / ($x + $y)}]]
    set right [format %.6f [expr {$y / ($x + $y)}]]
    if {$left <= 0 || $right <= 0} {
      error "BB delta $delta leaves an empty tier for PAR_SCALE_FACTOR=$target"
    }
    set tag "bb[string map {. p} $left]"
    if {[dict exists $points $tag]} { error "Duplicate BB point $tag at six decimals" }
    dict set points $tag [dict create tag $tag ub $ub base_balance [list $left $right] delta $delta]
  }
  return [dict values $points]
}

# Die geometry. Preserve polygon area when OpenDB returns coordinates.
proc _get_dbu {} {
  set db [ord::get_db]
  if {$db eq "NULL"} { utl::error PAR 910 "No db." }
  set tech [odb::dbDatabase_getTech $db]
  if {$tech eq "NULL"} { utl::error PAR 911 "No tech." }
  return [odb::dbTech_getDbUnitsPerMicron $tech]
}

proc _poly_bbox_area_dbu2 {coords} {
  set n [llength $coords]
  if {$n < 6 || ($n % 2) != 0} {
    utl::error PAR 912 "Invalid polygon die coords (need even count >= 6): $coords"
  }
  set area2 0.0

  set x0 [expr {double([lindex $coords 0])}]
  set y0 [expr {double([lindex $coords 1])}]
  set x_prev $x0
  set y_prev $y0

  set minx $x0; set maxx $x0
  set miny $y0; set maxy $y0

  for {set i 2} {$i < $n} {incr i 2} {
    set x [expr {double([lindex $coords $i])}]
    set y [expr {double([lindex $coords [expr {$i+1}]])}]
    if {$x < $minx} { set minx $x }
    if {$x > $maxx} { set maxx $x }
    if {$y < $miny} { set miny $y }
    if {$y > $maxy} { set maxy $y }
    set area2 [expr {$area2 + ($x_prev*$y - $x*$y_prev)}]
    set x_prev $x
    set y_prev $y
  }
  set area2 [expr {$area2 + ($x_prev*$y0 - $x0*$y_prev)}]
  set area2 [expr {abs($area2)}]
  return [list [expr {int($minx)}] [expr {int($miny)}] [expr {int($maxx)}] [expr {int($maxy)}] $area2]
}

proc _get_die_rect_coords_dbu {die} {
  set n [llength $die]
  if {$n >= 6 && $n % 2 == 0} { return [_poly_bbox_area_dbu2 $die] }
  if {$n == 4} {
    lassign $die lx ly ux uy
  } elseif {![catch {odb::Rect_xMin $die} lx]} {
    set ly [odb::Rect_yMin $die]
    set ux [odb::Rect_xMax $die]
    set uy [odb::Rect_yMax $die]
  } elseif {![catch {odb::dbBox_xMin $die} lx]} {
    set ly [odb::dbBox_yMin $die]
    set ux [odb::dbBox_xMax $die]
    set uy [odb::dbBox_yMax $die]
  } else {
    error "Unsupported OpenDB die area object"
  }
  return [list $lx $ly $ux $uy [expr {2.0 * ($ux - $lx) * ($uy - $ly)}]]
}

proc get_die_wh_area_um2 {} {
  set block [ord::get_db_block]
  if {$block eq "NULL"} { utl::error PAR 900 "No db block." }
  set dbu [_get_dbu]
  set die_obj [odb::dbBlock_getDieArea $block]
  lassign [_get_die_rect_coords_dbu $die_obj] lx ly ux uy area2_dbu2
  set w_um [expr {double($ux - $lx) / double($dbu)}]
  set h_um [expr {double($uy - $ly) / double($dbu)}]
  set a_um2 [expr {(double($area2_dbu2) * 0.5) / double($dbu*$dbu)}]
  return [list $w_um $h_um $a_um2]
}

proc _inst_area_dbu2 {inst} {
  set master [odb::dbInst_getMaster $inst]
  if {$master eq "NULL"} { return 0.0 }
  set w [odb::dbMaster_getWidth $master]
  set h [odb::dbMaster_getHeight $master]
  return [expr {double($w) * double($h)}]
}

proc partition_area_balance {parts target_base_balance} {
  set block [ord::get_db_block]
  if {$block eq "NULL"} { utl::error PAR 941 "No db block." }

  set a0 0.0
  set a1 0.0

  foreach inst [odb::dbBlock_getInsts $block] {
    set name [::pin3d::normalize_name [odb::dbInst_getName $inst]]
    if {![dict exists $parts $name]} { continue }
    set pid [dict get $parts $name]
    set area [_inst_area_dbu2 $inst]
    if {$pid == 0} {
      set a0 [expr {$a0 + $area}]
    } else {
      set a1 [expr {$a1 + $area}]
    }
  }

  set atot [expr {$a0 + $a1}]
  if {$atot <= 0.0} {
    utl::error PAR 942 "Partitioned area is zero when evaluating area balance."
  }

  set r0 [expr {$a0 / $atot}]
  set r1 [expr {$a1 / $atot}]

  set t0 [expr {double([lindex $target_base_balance 0])}]
  set t1 [expr {double([lindex $target_base_balance 1])}]
  set balance_err [expr {abs($r0 - $t0) + abs($r1 - $t1)}]

  return [dict create \
    area0 $a0 area1 $a1 \
    ratio0 $r0 ratio1 $r1 \
    target0 $t0 target1 $t1 \
    balance_err $balance_err]
}

# In BB mode the legacy IO side follows the larger realized partition.
# Break a tie using the requested split, then partition zero.
proc partition_pin_side {point ratios} {
  set left [dict get $ratios ratio0]
  set right [dict get $ratios ratio1]
  if {$left == $right} { lassign [dict get $point base_balance] left right }
  return [expr {$right > $left}]
}

# One traversal scores both IO policies. The multi-seed experiment counts
# internal cuts only. Each bit in the mask represents one occupied tier.
proc partition_cut_counts {parts policy {pin_side 0}} {
  if {$policy ni {internal legacy assigned}} { error "Unknown partition cut policy '$policy'" }
  if {$pin_side ni {0 1}} { error "Invalid IO partition '$pin_side'" }
  set block [ord::get_db_block]
  set internal 0
  set legacy 0
  set assigned 0
  set missing_ports {}
  foreach net [$block getNets] {
    if {[$net getSigType] in {POWER GROUND}} { continue }
    set mask 0
    foreach iterm [$net getITerms] {
      set name [[$iterm getInst] getName]
      if {![dict exists $parts $name]} { set name [::pin3d::normalize_name $name] }
      if {![dict exists $parts $name]} { continue }
      set mask [expr {$mask | (1 << [dict get $parts $name])}]
      if {$mask == 3} { break }
    }
    if {$policy eq "internal"} {
      if {$mask == 3} { incr internal }
      continue
    }
    set ports [$net getBTerms]
    set legacy_mask $mask
    if {[llength $ports]} { set legacy_mask [expr {$mask | (1 << $pin_side)}] }
    foreach port $ports {
      set name [::pin3d::normalize_name [$port getName]]
      if {![dict exists $parts $name]} {
        lappend missing_ports $name
        continue
      }
      set mask [expr {$mask | (1 << [dict get $parts $name])}]
    }
    if {$legacy_mask == 3} { incr legacy }
    if {$mask == 3} { incr assigned }
  }
  if {$policy eq "internal"} { return [dict create internal $internal] }
  if {[llength $missing_ports]} {
    if {$policy eq "assigned"} {
      error "Missing port assignments: [lrange $missing_ports 0 7]"
    }
    set assigned N/A
  }
  return [dict create legacy $legacy assigned $assigned]
}

proc partition_feasibility {cut budget} {
  set target [dict get $budget target]
  return [dict create cut $cut feasible [expr {$cut <= $target + [dict get $budget tol]}] \
    abs_diff [expr {abs($cut - $target)}]]
}

# Feasibility wins first. BB then minimizes area error. For infeasible
# points compare excess next, then cuts and UB. Keep the first exact tie.
proc candidate_better {cur best mode} {
  if {$best eq ""} { return 1 }
  if {[dict get $cur feasible] != [dict get $best feasible]} {
    return [dict get $cur feasible]
  }
  set keys {}
  if {$mode eq "BB_SWEEP"} { lappend keys balance_err }
  if {![dict get $cur feasible]} { lappend keys abs_diff }
  lappend keys cut ub
  foreach key $keys {
    set a [dict get $cur $key]
    set b [dict get $best $key]
    if {$a != $b} { return [expr {$a < $b}] }
  }
  return 0
}

proc partition_log_candidate {candidate budget} {
  dict with candidate {
    puts "INFO: policy=$pin_cut_policy legacy_cut=[dict get $cut_counts legacy] assigned_cut=[dict get $cut_counts assigned]"
    puts [format {INFO %s: STAT tag=%s ub=%.6f base_balance=%s pin_partition=%d target_balance=%s cut=%d target=%d tol=%d feasible=%s abs_diff=%d area_ratio={%.6f %.6f} target_balance_err=%.6f seed=%d} \
      [_ts] $tag $ub $base_balance $pin_partition $target_balance $cut [dict get $budget target] \
      [dict get $budget tol] $feasible $abs_diff $ratio0 $ratio1 $balance_err $seed]
  }
}

# Map the winning assignment in the live partition database. A separate
# technology name keeps tier routing layers out of the original 2D tech.
proc partition_map_views {solution def_out v_out} {
  set cell_map_path [file join $::env(MAPPING_PLATFORM_DIR) map.json]
  set impl [_get PIN3D_VIEW_IMPL tcl]
  if {$impl eq "python"} {
    # Retain the explicit file-based baseline for comparison experiments.
    ::pin3d::warn "Python baseline selected. Only the Tcl mapper localizes tie nets."
    set stem [file join $::env(RESULTS_DIR) [_get ORD_PARTITION_INPUT 2_3_physical_synth]]
    exec python3 [file join $::env(OPENROAD_SCRIPTS_DIR) generate_3d_views.py] \
      --def-in $stem.def --v-in $stem.v --partition $solution --cell-map $cell_map_path \
      --def-out $def_out --v-out $v_out >@stdout 2>@stderr
    return [dict create implementation python]
  }
  if {$impl ni {tcl ""}} { error "Unsupported PIN3D_VIEW_IMPL '$impl'" }

  set inputs [_get MAPPING_INPUTS]
  set lefs [lindex $inputs 0]
  if {[llength $lefs] < 2} { error "Missing 3D technology or cell LEFs for mapping" }
  log_cmd read_lef -tech -tech_name pin3d [lindex $lefs 0]
  foreach lef [lrange $lefs 1 end] {
    log_cmd read_lef -library -tech_name pin3d $lef
  }
  set paths [dict create partition_path $solution def_out $def_out v_out $v_out]
  set parts [::pin3d::parse_partition_file $solution]
  set cell_map [::pin3d::parse_cell_map $cell_map_path]
  return [::pin3d::map_and_write $paths $parts $cell_map [lrange $inputs 1 end]]
}
