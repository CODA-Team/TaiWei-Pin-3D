# Pre-CTS measurements, driver discovery and tier-local async branches.
# The port-tree implementation and its limits come from Pin-3D.
namespace eval ::pin3d::prects {
  proc electrical_counts {} {
    return [list [sta::max_slew_violation_count] \
                 [sta::max_capacitance_violation_count] \
                 [sta::max_fanout_violation_count]]
  }

  # Percentages refer to the shortest valid clock in the design's UI units.
  # An empty percentage means repair_timing_helper owns the absolute override.
  proc margin {pct} {
    if {$pct eq ""} { return [_get SETUP_SLACK_MARGIN] }
    if {$pct == 0} { return 0.0 }
    set shortest Inf
    foreach clock [all_clocks] {
      set period [get_property $clock period]
      if {[string is double -strict $period] && $period > 0 && $period < $shortest} {
        set shortest $period
      }
    }
    if {$shortest == Inf} { return 0.0 }
    return [expr {$shortest * ($pct / 100.0)}]
  }

  # repair_design returns no edit flag. Compare STA in its native units
  # and the area as well as checking the resizer's insertion counter.
  proc timing_state {} {
    return [list [sta::worst_slack -max] [sta::total_negative_slack -max] [rsz::design_area]]
  }

  # Only keep names between tier views. RSZ may replace DB objects.
  proc signal_driver {name} {
    set pin [sta::find_pin $name]
    if {$pin in {"" NULL} || ![$pin is_driver] || [$pin is_top_level_port]} { return "" }
    set it [sta::sta_to_db_pin $pin]
    if {$it in {"" NULL}} { return "" }
    set net [$it getNet]
    if {$net in {"" NULL} || [$net isDoNotTouch] || [$net isSpecial]
        || [$net getSigType] ni {SIGNAL RESET}} { return "" }
    set sta_net [$pin net]
    if {$sta_net in {"" NULL} || [llength [sta::net_driver_pins $sta_net]] != 1} { return "" }
    return $it
  }

  # Query OpenSTA once per snapshot, before changing any connectivity.
  # This build exposes per-pin violations through report_check_types.
  # Keep identities, not rounded values or a stack-wide count.
  proc overloaded_drivers {counts} {
    if {$counts eq {0 0 0}} { return {} }
    sta::redirect_string_begin
    try {
      report_check_types -max_slew -max_capacitance -max_fanout -violators -no_line_splits
    } finally {
      set report [sta::redirect_string_end]
    }
    set drivers {}
    foreach line [split $report "\n"] {
      if {![regexp {^(.+?)\s+\S+\s+\S+\s+\S+\s+\(VIOLATED\)\s*$} $line -> name]} { continue }
      set it [signal_driver [string trim $name]]
      if {$it ne ""} { dict set drivers [[$it getNet] getName] $it }
    }
    return $drivers
  }

  # The port builder in 4c cannot see through an existing buffer.
  # Give only overloaded, mixed internal nets a local async branch.
  # Finish a started branch on the other tier even if its shared
  # driver is now below the limit. Recheck the driver, net and loads.
  proc async_trees {tier drivers locks pending_var} {
    upvar 1 $pending_var pending
    dict for {name pin} $pending {
      set driver [signal_driver $pin]
      if {$driver ne "" && [[$driver getNet] getName] eq $name} {
        dict set drivers $name $driver
      }
    }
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

  # Snapshot by pin name. Setup may replace a driver or delete its net.
  proc local_overloads {tier counts} {
    set active {}
    dict for {net driver} [overloaded_drivers $counts] {
      set inst [$driver getInst]
      if {![$inst isDoNotTouch] && [_or_inst_tier $inst] eq $tier} {
        dict set active [_pin3d_iterm_full_name $driver] 1
      }
    }
    return $active
  }

  # A full-stack violation count cannot tell us whether setup introduced
  # a new driver on this tier. Compare stable pin names across that edit.
  proc has_new_overload {tier before counts} {
    dict for {pin unused} [local_overloads $tier $counts] {
      if {![dict exists $before $pin]} {
        puts "INFO(OR): design_opt tier=$tier new_overloaded_driver=$pin"
        return 1
      }
    }
    return 0
  }
}
