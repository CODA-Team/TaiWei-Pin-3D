# tier_masks.tcl
# Apply net and instance optimization masks without rebuilding rows.

# Keep timing weights on the placed netlist. In this OpenROAD revision even
# a virtual resize would rebuild buffer trees before rolling them back.
# Only change net locks, never instance placement status. Preserve user locks.
proc pin3d_with_gp_net_locks {timing_driven body} {
  if {!$timing_driven} { return [uplevel 1 $body] }

  set locked_here {}
  try {
    foreach net [[ord::get_db_block] getNets] {
      if {![$net isDoNotTouch]} {
        lappend locked_here $net
        $net setDoNotTouch 1
      }
    }
    uplevel 1 $body
  } finally {
    foreach net $locked_here {
      $net setDoNotTouch 0
    }
  }
}

proc _net_class_is_unlocked {allow_net klass} {
  switch -- $allow_net {
    all {
      return 1
    }
    upper_only {
      return [expr {$klass eq "upper_only" || $klass eq "mixed"}]
    }
    bottom_only {
      return [expr {$klass eq "bottom_only" || $klass eq "mixed"}]
    }
    default {
      error "Unexpected allow_net class '$allow_net'"
    }
  }
}

proc _set_net_dont_touch_flag {net_name flag quiet} {
  set net_obj [get_nets -quiet $net_name]
  if {$net_obj eq ""} {
    if {!$quiet} {
      puts "WARN(OR): cannot resolve net object for $net_name"
    }
    return 0
  }

  if {[catch {rsz::set_dont_touch_net $net_obj $flag} err]} {
    if {!$quiet} {
      if {$flag} {
        puts "WARN(OR): failed to lock net $net_name : $err"
      } else {
        puts "WARN(OR): failed to unlock net $net_name : $err"
      }
    }
    return 0
  }
  return 1
}

proc _pin3d_elapsed_ms {start_ms} {
  return [expr {[clock milliseconds] - $start_ms}]
}

proc _set_net_dont_touch_flag_batch {net_names flag quiet} {
  set total [llength $net_names]
  if {$total == 0} {
    return 0
  }

  set failures 0
  set chunk_size 256
  for {set idx 0} {$idx < $total} {incr idx $chunk_size} {
    set chunk [lrange $net_names $idx [expr {$idx + $chunk_size - 1}]]
    if {[llength $chunk] == 0} {
      continue
    }

    foreach net_name $chunk {
      if {![_set_net_dont_touch_flag $net_name $flag 1]} {
        incr failures
      }
    }
  }

  return $failures
}

proc _apply_net_class_optimization_mask {active_class quiet {skip_clock_nets 0}} {
  array set stats {
    upper_only_locked 0
    upper_only_unlocked 0
    bottom_only_locked 0
    bottom_only_unlocked 0
    mixed_locked 0
    mixed_unlocked 0
    unknown_locked 0
    unknown_unlocked 0
  }
  set ignore_cnt 0
  set fail_cnt 0
  set clock_skip_cnt 0
  set unlock_net_names {}
  set lock_net_names {}

  array set clock_net_lookup {}
  if {$skip_clock_nets} {
    foreach clock_net_name [_clock_net_name_set] {
      set clock_net_lookup($clock_net_name) 1
    }
  }

  set block [ord::get_db_block]
  foreach net [$block getNets] {
    set sig_type [$net getSigType]
    if {$sig_type eq "POWER" || $sig_type eq "GROUND"} {
      continue
    }

    set net_name [$net getName]
    if {$skip_clock_nets && [info exists clock_net_lookup($net_name)]} {
      lappend unlock_net_names $net_name
      incr clock_skip_cnt
      continue
    }

    set klass [_net_optimization_class $net]
    if {$klass eq "ignore"} {
      incr ignore_cnt
      continue
    }
    set unlock_net [_net_class_is_unlocked $active_class $klass]
    set lock_net [expr {!$unlock_net}]
    if {$lock_net} {
      lappend lock_net_names $net_name
    } else {
      lappend unlock_net_names $net_name
    }

    if {$lock_net} {
      incr stats(${klass}_locked)
    } else {
      incr stats(${klass}_unlocked)
    }
  }

  incr fail_cnt [_set_net_dont_touch_flag_batch $unlock_net_names 0 $quiet]
  incr fail_cnt [_set_net_dont_touch_flag_batch $lock_net_names 1 $quiet]

  if {!$quiet} {
    puts "INFO(OR): Applied staged net-class mask for active_class=$active_class"
    puts "INFO(OR):   upper_only unlocked=$stats(upper_only_unlocked) locked=$stats(upper_only_locked)"
    puts "INFO(OR):   bottom_only unlocked=$stats(bottom_only_unlocked) locked=$stats(bottom_only_locked)"
    puts "INFO(OR):   mixed unlocked=$stats(mixed_unlocked) locked=$stats(mixed_locked)"
    puts "INFO(OR):   unknown unlocked=$stats(unknown_unlocked) locked=$stats(unknown_locked)"
    puts "INFO(OR):   ignored=$ignore_cnt clock_skipped=$clock_skip_cnt failures=$fail_cnt"
  }
}

proc _pin3d_boolean_env {name default_value} {
  if {![info exists ::env($name)] || [string trim $::env($name)] eq ""} {
    return $default_value
  }
  set value [string tolower [string trim $::env($name)]]
  return [expr {$value ni {0 false off no disabled}}]
}

proc _set_inst_dont_touch_flags {insts protect quiet} {
  set touched 0
  set verified 0
  set failures 0
  set target_state [expr {$protect ? 1 : 0}]
  foreach inst $insts {
    if {[catch {set inst_name [$inst getName]} err]} {
      incr failures
      if {!$quiet} {
        puts "WARN(OR): cannot read ODB instance name for dont_touch=$target_state : $err"
      }
      continue
    }
    if {[catch {$inst setDoNotTouch $target_state} err]} {
      incr failures
      if {!$quiet} {
        puts "WARN(OR): cannot set ODB instance $inst_name dont_touch=$target_state : $err"
      }
      continue
    }
    incr touched
    if {[catch {set actual_state [$inst isDoNotTouch]} err]} {
      incr failures
      if {!$quiet} {
        puts "WARN(OR): cannot verify ODB instance $inst_name dont_touch state : $err"
      }
      continue
    }
    if {[expr {$actual_state ? 1 : 0}] != $target_state} {
      incr failures
      if {!$quiet} {
        puts "WARN(OR): ODB instance $inst_name dont_touch verification failed expected=$target_state actual=$actual_state"
      }
      continue
    }
    incr verified
  }
  return [dict create requested [llength $insts] touched $touched verified $verified failures $failures]
}

proc _apply_inactive_tier_cell_dont_touch {active_tier quiet} {
  if {![_pin3d_boolean_env PIN3D_INACTIVE_TIER_DONT_TOUCH 1]} {
    if {!$quiet} {
      puts "INFO(OR): PIN3D_INACTIVE_TIER_DONT_TOUCH=off; cell mask skipped"
    }
    return
  }

  set active_insts {}
  set inactive_insts {}
  foreach inst [[ord::get_db_block] getInsts] {
    set inst_tier [_or_inst_tier $inst]
    if {$inst_tier ni {upper bottom}} {
      continue
    }
    if {$inst_tier eq $active_tier} {
      lappend active_insts $inst
    } else {
      lappend inactive_insts $inst
    }
  }

  set active_result [_set_inst_dont_touch_flags $active_insts 0 $quiet]
  set inactive_result [_set_inst_dont_touch_flags $inactive_insts 1 $quiet]
  set failures [expr {[dict get $active_result failures] + [dict get $inactive_result failures]}]
  if {!$quiet} {
    puts "INFO(OR): Tier cell mask active=$active_tier active_requested=[dict get $active_result requested] active_unlocked=[dict get $active_result verified] inactive_requested=[dict get $inactive_result requested] inactive_locked=[dict get $inactive_result verified] failures=$failures"
  }
  if {$failures > 0 ||
      [dict get $active_result requested] != [dict get $active_result verified] ||
      [dict get $inactive_result requested] != [dict get $inactive_result verified]} {
    error "Failed to apply and verify inactive-tier cell mask for active tier $active_tier"
  }
}

proc _release_tier_cell_dont_touch {quiet} {
  if {![_pin3d_boolean_env PIN3D_INACTIVE_TIER_DONT_TOUCH 1]} {
    return
  }
  set tier_insts {}
  foreach inst [[ord::get_db_block] getInsts] {
    set inst_tier [_or_inst_tier $inst]
    if {$inst_tier ni {upper bottom}} {
      continue
    }
    lappend tier_insts $inst
  }
  set result [_set_inst_dont_touch_flags $tier_insts 0 $quiet]
  if {!$quiet} {
    puts "INFO(OR): Released tier cell mask requested=[dict get $result requested] unlocked=[dict get $result verified] failures=[dict get $result failures]"
  }
  if {[dict get $result failures] > 0 ||
      [dict get $result requested] != [dict get $result verified]} {
    error "Failed to release and verify tier cell mask"
  }
}

# Apply net/cell optimization locks without changing libraries or rows.
#   net_class:     all = no tier restrictions; upper_only = upper + mixed;
#                  bottom_only = bottom + mixed. A tier-only mask locks unknown nets.
#                  Power/ground and ignored nets are untouched.
#   cell_policy:   upper/bottom = protect the opposite tier;
#                  release = unlock ordinary cells on both tiers;
#                  keep = leave the ordinary cell mask unchanged.
#   -quiet:         1 suppresses mask details.
#   -skip_clock_nets: 1 excludes identified clocks from net-class locking.
proc pin3d_apply_netlist_masks {net_class cell_policy args} {
  array set opt {-quiet 0 -skip_clock_nets 0}
  foreach {key value} $args {
    if {![info exists opt($key)] || $value ni {0 1}} { error "Invalid mask option $key $value" }
    set opt($key) $value
  }
  set quiet $opt(-quiet)
  set skip_clock_nets $opt(-skip_clock_nets)
  _apply_net_class_optimization_mask $net_class $quiet $skip_clock_nets
  switch -- $cell_policy {
    upper - bottom { _apply_inactive_tier_cell_dont_touch $cell_policy $quiet }
    release { _release_tier_cell_dont_touch $quiet }
    keep {}
    default { error "Invalid cell mask policy '$cell_policy'" }
  }
}
