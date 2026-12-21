# ============================================================
# tier_local_tree.tcl
# DesignOpt groups high-fanout input loads on the active tier by proximity.
# Each qualifying port gets one local root per tier. Overloaded mixed nets
# can also receive an async branch. Both paths keep other-tier loads intact.
# Source placement_utils.tcl before calling the builder.
# ============================================================

namespace eval ::pin3d_local_tree {}

proc ::pin3d_local_tree::env_positive_int {name default_value} {
  if {![info exists ::env($name)] || [string trim $::env($name)] eq ""} {
    return $default_value
  }
  set value [string trim $::env($name)]
  if {![string is integer -strict $value] || $value < 1} {
    puts "WARN(OR): $name='$value' is not a positive integer; using $default_value"
    return $default_value
  }
  return $value
}

# Select a single-input buffer with a site on the active tier. Keep the
# same drive/name order for ties and fall back to the largest available cell.
proc ::pin3d_local_tree::buffer_candidates {tier} {
  set candidates {}
  foreach lib [::odb::dbDatabase_getLibs [ord::get_db]] {
    foreach master [::odb::dbLib_getMasters $lib] {
      set name [$master getName]
      if {![regexp -nocase {^buf} $name] || ![master_has_site $master]} { continue }
      if {$tier eq "upper" && ![string match "*_upper" $name]} { continue }
      if {$tier eq "bottom" && ![regexp {_(bottom|lower)$} $name]} { continue }
      lassign [_pin3d_master_signal_io_summary $master] inputs outputs in_pin out_pin
      if {$inputs != 1 || $outputs != 1 || $in_pin eq "" || $out_pin eq ""} { continue }

      set drive 999999
      regexp -nocase {[_x]([0-9]+)[a-z]*(?:_|$)} $name -> drive
      lappend candidates [list $drive $name $master $in_pin $out_pin]
    }
  }
  return [lsort -integer -index 0 [lsort -dictionary -index 1 $candidates]]
}

proc ::pin3d_local_tree::choose_buffer {tier load_count} {
  variable candidates
  if {![info exists candidates($tier)]} {
    set candidates($tier) [buffer_candidates $tier]
  }
  if {![llength $candidates($tier)]} { error "No usable $tier buffer master for local trees" }

  set fanout_per_drive [env_positive_int PIN3D_LOCAL_TREE_FANOUT_PER_DRIVE 24]
  set required 1
  while {$required * $fanout_per_drive < $load_count} {
    set required [expr {2 * $required}]
  }
  foreach cell $candidates($tier) {
    if {[lindex $cell 0] >= $required} { break }
  }
  return [linsert $cell 0 $required]
}

proc ::pin3d_local_tree::init_existing_names {block} {
  variable NAME_SET
  array unset NAME_SET
  foreach net [$block getNets] {
    set NAME_SET([$net getName]) 1
  }
  foreach inst [$block getInsts] {
    set NAME_SET([$inst getName]) 1
  }
}

proc ::pin3d_local_tree::ensure_unique_name {base_name} {
  variable NAME_SET
  set name $base_name
  set idx 0
  while {[info exists NAME_SET($name)]} {
    incr idx
    set name "${base_name}_${idx}"
  }
  set NAME_SET($name) 1
  return $name
}

proc ::pin3d_local_tree::iterm_record {iterm} {
  set inst [$iterm getInst]
  set loc [$inst getLocation]
  set x [lindex $loc 0]
  set y [lindex $loc 1]
  if {$x eq ""} { set x 0 }
  if {$y eq ""} { set y 0 }
  return [list $x $y [_pin3d_iterm_full_name $iterm] $iterm]
}

proc ::pin3d_local_tree::compare_x {left right} {
  set cmp [expr {[lindex $left 0] < [lindex $right 0] ? -1 : ([lindex $left 0] > [lindex $right 0] ? 1 : 0)}]
  if {$cmp != 0} { return $cmp }
  set cmp [expr {[lindex $left 1] < [lindex $right 1] ? -1 : ([lindex $left 1] > [lindex $right 1] ? 1 : 0)}]
  if {$cmp != 0} { return $cmp }
  return [string compare [lindex $left 2] [lindex $right 2]]
}

proc ::pin3d_local_tree::compare_y {left right} {
  set cmp [expr {[lindex $left 1] < [lindex $right 1] ? -1 : ([lindex $left 1] > [lindex $right 1] ? 1 : 0)}]
  if {$cmp != 0} { return $cmp }
  set cmp [expr {[lindex $left 0] < [lindex $right 0] ? -1 : ([lindex $left 0] > [lindex $right 0] ? 1 : 0)}]
  if {$cmp != 0} { return $cmp }
  return [string compare [lindex $left 2] [lindex $right 2]]
}

proc ::pin3d_local_tree::spatial_groups {records max_group_size} {
  set count [llength $records]
  if {$count == 0} {
    return {}
  }

  set min_x [lindex [lindex $records 0] 0]
  set max_x $min_x
  set min_y [lindex [lindex $records 0] 1]
  set max_y $min_y
  foreach record $records {
    set x [lindex $record 0]
    set y [lindex $record 1]
    if {$x < $min_x} { set min_x $x }
    if {$x > $max_x} { set max_x $x }
    if {$y < $min_y} { set min_y $y }
    if {$y > $max_y} { set max_y $y }
  }
  if {[expr {$max_x - $min_x}] >= [expr {$max_y - $min_y}]} {
    set sorted [lsort -command ::pin3d_local_tree::compare_x $records]
  } else {
    set sorted [lsort -command ::pin3d_local_tree::compare_y $records]
  }

  set group_count [expr {int(ceil(double($count) / double($max_group_size)))}]
  set base_size [expr {$count / $group_count}]
  set remainder [expr {$count % $group_count}]
  set groups {}
  set begin 0
  for {set group_idx 0} {$group_idx < $group_count} {incr group_idx} {
    set group_size [expr {$base_size + ($group_idx < $remainder ? 1 : 0)}]
    set end [expr {$begin + $group_size - 1}]
    lappend groups [lrange $sorted $begin $end]
    set begin [expr {$end + 1}]
  }
  return $groups
}

# An input clock can still have USE SIGNAL in the DEF. Follow the SDC
# source port to the actual OpenDB net, even when their names differ.
proc ::pin3d_local_tree::clock_port_nets {} {
  set clocks {}
  foreach clock [all_clocks] {
    foreach pin [$clock sources] {
      if {![$pin is_top_level_port]} { continue }
      set port [sta::sta_to_db_port [$pin port]]
      set net [$port getNet]
      if {$net ne "NULL"} { dict set clocks [$net getId] 1 }
    }
  }
  return $clocks
}

proc ::pin3d_local_tree::port_loads {net tier} {
  set loads {}
  foreach iterm [$net getITerms] {
    set mterm [$iterm getMTerm]
    if {[_pin3d_safe_sigtype_from_mterm $mterm] in {POWER GROUND}} {
      continue
    }
    if {[_pin3d_safe_iotype_from_mterm $mterm] ne "INPUT"} {
      continue
    }
    set inst [$iterm getInst]
    # Only count loads that can be reconnected on this tier.
    if {[$inst isDoNotTouch] || [_or_inst_tier $inst] ne $tier} { continue }
    lappend loads $iterm
  }
  return $loads
}

proc ::pin3d_local_tree::group_centroid {group} {
  set sum_x 0.0
  set sum_y 0.0
  foreach record $group {
    set sum_x [expr {$sum_x + double([lindex $record 0])}]
    set sum_y [expr {$sum_y + double([lindex $record 1])}]
  }
  set count [llength $group]
  return [list [expr {round($sum_x / $count)}] [expr {round($sum_y / $count)}]]
}

proc ::pin3d_local_tree::create_parent_buffer {block root_net group tier label level branch_idx report_fh} {
  set load_count [llength $group]
  lassign [choose_buffer $tier $load_count] required_drive chosen_drive master_name master input_pin output_pin
  regsub -all {[^A-Za-z0-9_]} $label "_" safe_label
  set stem "${safe_label}__PIN3D_LTREE_${tier}_L${level}_B${branch_idx}"
  set inst_name [ensure_unique_name $stem]
  set child_net_name [ensure_unique_name "${stem}_NET"]
  set inst [odb::dbInst_create $block $master $inst_name]
  if {$inst eq "" || $inst eq "NULL"} {
    error "Failed to create local-tree buffer '$inst_name'"
  }
  set child_net [odb::dbNet_create $block $child_net_name]
  if {$child_net eq "" || $child_net eq "NULL"} {
    catch {delete_instance $inst_name}
    error "Failed to create local-tree net '$child_net_name'"
  }
  catch {$child_net setSigType [$root_net getSigType]}

  set input_iterm [$inst findITerm $input_pin]
  set output_iterm [$inst findITerm $output_pin]
  if {$input_iterm eq "" || $output_iterm eq ""} {
    catch {delete_instance $inst_name}
    catch {::odb::dbNet_destroy $child_net}
    error "Cannot find $master_name local-tree pins $input_pin/$output_pin"
  }

  lassign [::pin3d_local_tree::group_centroid $group] x y
  $inst setLocation $x $y
  set anchor_iterm [lindex [lindex $group 0] 3]
  set anchor_inst [$anchor_iterm getInst]
  catch {$inst setOrient [$anchor_inst getOrient]}
  catch {$inst setPlacementStatus PLACED}

  $input_iterm connect $root_net
  $output_iterm connect $child_net
  foreach record $group {
    set load_iterm [lindex $record 3]
    $load_iterm connect $child_net
  }

  puts $report_fh "  BUFFER level=$level branch=$branch_idx inst=$inst_name master=$master_name loads=$load_count chosen_drive=$chosen_drive required_drive=$required_drive x=$x y=$y net=$child_net_name"
  return [list $x $y [_pin3d_iterm_full_name $input_iterm] $input_iterm]
}

proc ::pin3d_local_tree::build_port_tree {block root_net loads tier label branch_factor report_fh} {
  set direct_fanout [llength $loads]

  puts $report_fh "DOMAIN label=$label tier=$tier root_net=[$root_net getName] direct_fanout=$direct_fanout action=build branch_factor=$branch_factor"
  set current {}
  foreach load $loads {
    lappend current [::pin3d_local_tree::iterm_record $load]
  }

  set level 0
  set buffer_count 0
  while {1} {
    incr level
    set parent_inputs {}
    set branch_idx 0
    foreach group [::pin3d_local_tree::spatial_groups $current $branch_factor] {
      lappend parent_inputs [::pin3d_local_tree::create_parent_buffer \
        $block $root_net $group $tier $label $level $branch_idx $report_fh]
      incr buffer_count
      incr branch_idx
    }
    set current $parent_inputs
    if {[llength $current] <= $branch_factor} {
      break
    }
  }

  if {[llength $current] > 1} {
    incr level
    set current [list [::pin3d_local_tree::create_parent_buffer \
      $block $root_net $current $tier $label $level 0 $report_fh]]
    incr buffer_count
  }

  puts $report_fh "DOMAIN_DONE label=$label buffers=$buffer_count levels=$level root_loads=[llength $current]"
  return $buffer_count
}

proc pin3d_build_local_trees_for_tier {tier args} {
  set tier [string tolower [string trim $tier]]
  if {$tier ni {upper bottom}} {
    error "pin3d_build_local_trees_for_tier: tier must be upper or bottom"
  }
  array set opt {
    -report ""
  }
  if {([llength $args] % 2) != 0} {
    error "pin3d_build_local_trees_for_tier: args must be key-value pairs, got: $args"
  }
  foreach {key value} $args {
    if {![info exists opt($key)]} {
      error "pin3d_build_local_trees_for_tier: unknown option $key"
    }
    set opt($key) $value
  }

  set min_fanout [::pin3d_local_tree::env_positive_int PIN3D_LOCAL_TREE_MIN_FANOUT 32]
  set port_min_fanout [::pin3d_local_tree::env_positive_int PIN3D_PORT_ROOT_MIN_FANOUT $min_fanout]
  set branch_factor [::pin3d_local_tree::env_positive_int PIN3D_LOCAL_TREE_BRANCH_FACTOR 32]
  if {$branch_factor < 2} {
    puts "WARN(OR): PIN3D_LOCAL_TREE_BRANCH_FACTOR must be >= 2; using 2"
    set branch_factor 2
  }

  if {$opt(-report) eq ""} {
    set opt(-report) [file join [_get LOG_DIR] "pin3d_local_tree_${tier}.rpt"]
  }
  set report_fh [open $opt(-report) w]
  puts $report_fh "# PIN3D tier-local buffer-tree report"
  puts $report_fh "# tier=$tier min_fanout=$min_fanout port_min_fanout=$port_min_fanout branch_factor=$branch_factor"

  set block [ord::get_db_block]
  set tree_count 0
  set buffer_count 0
  if {[legacy_repair_flag PIN3D_PORT_TREE_ENABLE 1]} {
    # Rebuild name and master lookups for this tier and the current database.
    unset -nocomplain ::pin3d_local_tree::candidates($tier)
    ::pin3d_local_tree::init_existing_names $block
    set clocks [::pin3d_local_tree::clock_port_nets]
    array set seen {}
    foreach bterm [$block getBTerms] {
      set net [$bterm getNet]
      if {$net eq "" || $net eq "NULL"} { continue }
      if {[$bterm getIoType] ni {INPUT INOUT}} { continue }
      if {[$net isDoNotTouch] || [$net getSigType] in {CLOCK POWER GROUND}
          || [dict exists $clocks [$net getId]]} { continue }

      set net_name [$net getName]
      if {[info exists seen($net_name)]} { continue }
      set seen($net_name) 1
      set loads [::pin3d_local_tree::port_loads $net $tier]
      if {[llength $loads] < $port_min_fanout} { continue }
      set label "${net_name}:port_source"
      incr buffer_count [::pin3d_local_tree::build_port_tree $block $net $loads $tier \
        $label $branch_factor $report_fh]
      incr tree_count
    }
  }

  puts $report_fh "SUMMARY tier=$tier trees=$tree_count buffers=$buffer_count"
  close $report_fh
  pin3d_metrics_invalidate_cache
  puts "INFO(OR): PIN3D local trees tier=$tier trees=$tree_count buffers=$buffer_count report=$opt(-report)"
  return [dict create trees $tree_count buffers $buffer_count report $opt(-report)]
}

# Handle async loads on overloaded internal nets that span both dies.
# Keep driver names, never OpenDB handles, across the tier switch.
proc ::pin3d_local_tree::build_async_trees {tier drivers locks pending_var} {
  upvar 1 $pending_var pending
  set pending {}
  if {![dict size $drivers]} { return 0 }
  set block [ord::get_db_block]
  set clocks [_clock_net_name_set]
  set mixed {}
  dict for {name driver} $drivers {
    set net [$driver getNet]
    if {[$net getBTermCount] || $name in $clocks
        || [dict exists $locks instances [[$driver getInst] getName]]
        || [_net_optimization_class $net] ne "mixed"} { continue }
    dict set mixed $name $net
  }
  if {![dict size $mixed]} { return 0 }

  set groups {}
  foreach pin [all_registers -async_pins] {
    set it [sta::sta_to_db_pin $pin]
    if {$it in {"" NULL}} { continue }
    set net [$it getNet]
    if {$net in {"" NULL} || ![dict exists $mixed [$net getName]]} { continue }
    set inst [$it getInst]
    if {[$inst isDoNotTouch] || [$inst getPlacementStatus] in {FIRM LOCKED COVER}
        || [_or_inst_tier $inst] ne $tier
        || [_pin3d_safe_iotype_from_mterm [$it getMTerm]] ne "INPUT"} { continue }
    dict lappend groups [$net getName] $it
  }

  set min_loads [::pin3d_local_tree::env_positive_int PIN3D_LOCAL_TREE_MIN_FANOUT 32]
  set fanout [::pin3d_local_tree::env_positive_int PIN3D_LOCAL_TREE_BRANCH_FACTOR 32]
  set branch [expr {max(2, $fanout)}]
  set added 0
  foreach name [lsort [dict keys $groups]] {
    set loads [dict get $groups $name]
    if {[llength $loads] < $min_loads} { continue }
    if {!$added} {
      unset -nocomplain ::pin3d_local_tree::candidates($tier)
      ::pin3d_local_tree::init_existing_names $block
    }
    dict set pending $name [_pin3d_iterm_full_name [dict get $drivers $name]]
    incr added [::pin3d_local_tree::build_port_tree $block [dict get $mixed $name] \
      $loads $tier "$name:async_branch" $branch stdout]
  }
  return $added
}
