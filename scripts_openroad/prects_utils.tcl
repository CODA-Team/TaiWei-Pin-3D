# Full-stack measurements and driver selection for pre-CTS repair.
# Netlist edits and their order are controlled by design_opt_3d.tcl.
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

  # A previously overloaded driver may be below its limit after upper
  # repair. Re-resolve the saved names before finishing its bottom branch.
  proc async_drivers {counts pending} {
    set drivers [overloaded_drivers $counts]
    dict for {name pin} $pending {
      set driver [signal_driver $pin]
      if {$driver ne "" && [[$driver getNet] getName] eq $name} {
        dict set drivers $name $driver
      }
    }
    return $drivers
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

  # Only electrical repair can act on new drivers. Avoid a full pin
  # report in timing-only runs.
  proc setup_snapshot {tier opt} {
    set counts [electrical_counts]
    set drivers {}
    if {![dict get $opt skip_design]} {
      set drivers [local_overloads $tier $counts]
    }
    return [list $counts $drivers]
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

  # Downsizing needs setup headroom, clean hold and no electrical violations.
  proc power_allowed {reserve} {
    expr {[sta::worst_slack -max] >= $reserve
          && [sta::worst_slack_vertex max] ni {"" NULL}
          && [sta::worst_slack -min] >= 0 && [electrical_counts] eq {0 0 0}}
  }

  # Count an insertion even if area, worst slack and violation counts tie.
  proc cleanup_changed {previous counts} {
    expr {[rsz::repair_design_buffer_count] != 0 || [timing_state] ne $previous
          || [electrical_counts] ne $counts}
  }
}
