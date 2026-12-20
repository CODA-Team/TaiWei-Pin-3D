if {![llength [info commands log_cmd]]} {
  source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
}

source [file join [file dirname [info script]] stage_record.tcl]

proc report_puts { out } {
  upvar 1 when when
  upvar 1 filename filename
  set fileId [open $filename a]
  puts $fileId $out
  close $fileId
}

# Primary inputs use the operating voltage of the external interface. In the
# absence of an SDC operating condition, the first library of each corner
# defines the interface (the bottom library in the 3D platform configs).
proc _input_net_voltage {scene} {
  set conditions [sta::operating_conditions max]
  if {$conditions ne "NULL"} { return [$conditions voltage] }

  set key LIB_FILES_[string toupper $scene]
  if {![info exists ::env($key)]} {
    return [[sta::default_operating_conditions] voltage]
  }
  set first_lib [file normalize [lindex $::env($key) 0]]
  foreach lib [get_libs *] {
    if {[file normalize [get_property $lib filename]] eq $first_lib} {
      set conditions [$lib default_operating_conditions]
      if {$conditions ne "NULL"} { return [$conditions voltage] }
    }
  }
  error "Missing input-net operating voltage for $scene in $first_lib"
}

# OpenSTA sums cell outputs. Add only the segment driven by a primary input.
# The STA activity tuple starts with transitions/second, including both edges
# of each clock. The load is the connected pin and wire capacitance in farads.
proc _input_net_switching_power {scene voltage} {
  set watts 0.0
  foreach port [all_inputs] {
    if {[get_property $port direction] ne "input"} { continue }
    set pin [sta::get_port_pin $port]
    set term [$pin term]
    if {$term eq "NULL"} { continue }
    set net [$term net]
    if {$net eq "NULL" || [$net is_power] || [$net is_ground]} { continue }
    if {[sta::net_driver_pins $net] ne $pin} {
      puts "WARN(OR): Skipping input [get_full_name $port] without a unique driver"
      continue
    }
    lassign [get_property $port activity] density
    set cap [$net capacitance $scene max]
    set watts [expr {$watts + 0.5 * $cap * $voltage * $voltage * $density}]
  }
  return $watts
}

# Use the same unrounded values as report_power_metric. Keep the OpenSTA
# subtotal visible and publish one input-inclusive Total for all consumers.
proc report_power_with_inputs {filename} {
  set original [sta::cmd_scene]
  set scenes [list $original]
  if {[env_var_exists_and_non_empty CORNERS]} { set scenes $::env(CORNERS) }
  set out [open $filename a]
  try {
    foreach scene $scenes {
      # get_property reads activity from the current scene.
      if {$scene ne [sta::cmd_scene]} { sta::set_cmd_scene $scene }
      set groups [lassign [sta::design_power $scene] internal switching leakage cells]
      set voltage [_input_net_voltage $scene]
      set inputs [_input_net_switching_power $scene $voltage]
      set total [expr {$cells + $inputs}]
      set switching [expr {$switching + $inputs}]

      puts $out [format "Corner: %s    Input voltage: %.6g V" $scene $voltage]
      puts $out [format "%-20s %15s %15s %15s %15s %7s" "Group (W)" Internal Switching Leakage Total Share]
      # sta::design_power returns four values per group in this order.
      set labels {Sequential Combinational Clock Macro Pad {Input nets} Total}
      lappend groups 0 $inputs 0 $inputs $internal $switching $leakage $total
      foreach group $labels {i s l t} $groups {
        if {$group eq "Total"} { puts $out [string repeat - 92] }
        set share [expr {$total > 0 ? 100.0 * $t / $total : 0.0}]
        puts $out [format "%-20s %15.8e %15.8e %15.8e %15.8e %6.1f%%" $group $i $s $l $t $share]
      }
      puts $out [format "OpenSTA cell subtotal (W): %.8e" $cells]

      # The final summary and evaluation JSON use the first reported corner.
      if {$scene eq [lindex $scenes 0]} {
        utl::metric_float power__internal__total $internal
        utl::metric_float power__switching__total $switching
        utl::metric_float power__leakage__total $leakage
        utl::metric_float power__input_net__switching $inputs
        utl::metric_float power__total $total
        set ::pin3d_power_w $total
      }
    }
  } finally {
    if {[sta::cmd_scene] ne $original} { sta::set_cmd_scene $original }
    close $out
  }
}

# Run each check independently. OpenSTA returns true for a clean check and
# prints the count on failure. Preserve the original warning in 6_finish.rpt.
proc _check_setup_count {filename option label} {
  set start [file size $filename]
  if {[catch {check_setup $option >> $filename} passed]} {
    puts "WARN(OR): check_setup $option unavailable: $passed"
    return N/A
  }
  if {$passed eq "1"} { return 0 }
  if {$passed eq "0"} {
    set fh [open $filename r]
    seek $fh $start
    set text [string trim [read $fh]]
    close $fh
    set pattern [format {^Warning: There (?:is|are) ([0-9]+) %ss?\.$} $label]
    if {[regexp $pattern $text _ count] && $count > 0} { return $count }
  }
  puts "WARN(OR): unknown result for check_setup $option"
  return N/A
}

proc report_metrics { stage when { include_erc true } { include_clock_skew true } } {
  if { [env_var_equals SKIP_REPORT_METRICS 1] } {
    return
  }
  puts "Report metrics stage $stage, $when..."
  set filename $::env(REPORTS_DIR)/${stage}_[string map {" " "_"} $when].rpt
  set fileId [open $filename w]
  close $fileId
  set precision {}
  if {$when eq "finish"} {
    # The STA UI unit can differ from the SPEF time unit. Preserve small
    # violations and positive slack in both analysis directions.
    report_puts "Time Unit [sta::unit_scale_suffix time]"
    set unconstrained [_check_setup_count $filename -unconstrained_endpoints {unconstrained endpoint}]
    set unclocked [_check_setup_count $filename -no_clock {unclocked register/latch pin}]
    report_puts "unconstrained endpoint count $unconstrained"
    report_puts "unclocked register/latch pin count $unclocked"
    set precision {-digits 6}
  }
  report_puts "\n=========================================================================="
  report_puts "$when report_tns"
  report_puts "--------------------------------------------------------------------------"
  report_tns {*}$precision >> $filename
  if {$when eq "finish"} { report_tns -min {*}$precision >> $filename }
  report_tns_metric
  report_tns_metric -hold
  
  # print timing information to terminal
  puts -nonewline "$when report_tns"
  report_tns
  puts -nonewline "$when report_wns"
  report_wns
  puts -nonewline "$when report_ecp"
  report_clock_min_period -include_port_paths

  report_puts "\n=========================================================================="
  report_puts "$when report_wns"
  report_puts "--------------------------------------------------------------------------"
  report_wns {*}$precision >> $filename
  if {$when eq "finish"} { report_wns -min {*}$precision >> $filename }

  report_puts "\n=========================================================================="
  report_puts "$when report_worst_slack"
  report_puts "--------------------------------------------------------------------------"
  report_worst_slack {*}$precision >> $filename
  if {$when eq "finish"} { report_worst_slack -min {*}$precision >> $filename }
  report_worst_slack_metric
  report_worst_slack_metric -hold

  report_puts "\n=========================================================================="
  report_puts "$when report_clock_min_period"
  report_puts "--------------------------------------------------------------------------"
  report_clock_min_period -include_port_paths >> $filename
  report_fmax_metric

  if { $include_clock_skew } {
    report_puts "\n=========================================================================="
    report_puts "$when report_clock_skew"
    report_puts "--------------------------------------------------------------------------"
    report_clock_skew -setup {*}$precision >> $filename
    if {$when eq "finish"} { report_clock_skew -hold {*}$precision >> $filename }
    report_clock_skew_metric
    report_clock_skew_metric -hold
  }

  report_puts "\n=========================================================================="
  report_puts "$when report_checks -path_delay min"
  report_puts "--------------------------------------------------------------------------"
  report_checks -path_delay min -fields {slew cap input net fanout} \
    -format full_clock_expanded >> $filename

  report_puts "\n=========================================================================="
  report_puts "$when report_checks -path_delay max"
  report_puts "--------------------------------------------------------------------------"
  report_checks -path_delay max -fields {slew cap input net fanout} \
    -format full_clock_expanded >> $filename

  report_puts "\n=========================================================================="
  report_puts "$when report_checks -unconstrained"
  report_puts "--------------------------------------------------------------------------"
  report_checks -unconstrained -fields {slew cap input net fanout} \
    -format full_clock_expanded >> $filename

  if { $include_erc } {
    report_puts "\n=========================================================================="
    report_puts "$when report_check_types -max_slew -max_cap -max_fanout -violators"
    report_puts "--------------------------------------------------------------------------"
    report_check_types -max_slew -max_capacitance -max_fanout -violators >> $filename

    report_erc_metrics

    report_puts "\n=========================================================================="
    report_puts "$when max_slew_check_slack"
    report_puts "--------------------------------------------------------------------------"
    report_puts "[sta::max_slew_check_slack]"

    report_puts "\n=========================================================================="
    report_puts "$when max_slew_check_limit"
    report_puts "--------------------------------------------------------------------------"
    report_puts "[sta::max_slew_check_limit]"

    if { [sta::max_slew_check_limit] < 1e30 } {
      report_puts "\n=========================================================================="
      report_puts "$when max_slew_check_slack_limit"
      report_puts "--------------------------------------------------------------------------"
      report_puts [format "%.4f" [sta::max_slew_check_slack_limit]]
    }

    report_puts "\n=========================================================================="
    report_puts "$when max_fanout_check_slack"
    report_puts "--------------------------------------------------------------------------"
    report_puts "[sta::max_fanout_check_slack]"

    report_puts "\n=========================================================================="
    report_puts "$when max_fanout_check_limit"
    report_puts "--------------------------------------------------------------------------"
    report_puts "[sta::max_fanout_check_limit]"

    if { [sta::max_fanout_check_limit] < 1e30 } {
      report_puts "\n=========================================================================="
      report_puts "$when max_fanout_check_slack_limit"
      report_puts "--------------------------------------------------------------------------"
      report_puts [format "%.4f" [sta::max_fanout_check_slack_limit]]
    }

    report_puts "\n=========================================================================="
    report_puts "$when max_capacitance_check_slack"
    report_puts "--------------------------------------------------------------------------"
    report_puts "[sta::max_capacitance_check_slack]"

    report_puts "\n=========================================================================="
    report_puts "$when max_capacitance_check_limit"
    report_puts "--------------------------------------------------------------------------"
    report_puts "[sta::max_capacitance_check_limit]"

    if { [sta::max_capacitance_check_limit] < 1e30 } {
      report_puts "\n=========================================================================="
      report_puts "$when max_capacitance_check_slack_limit"
      report_puts "--------------------------------------------------------------------------"
      report_puts [format "%.4f" [sta::max_capacitance_check_slack_limit]]
    }

    report_puts "\n=========================================================================="
    report_puts "$when max_slew_violation_count"
    report_puts "--------------------------------------------------------------------------"
    report_puts "max slew violation count [sta::max_slew_violation_count]"

    report_puts "\n=========================================================================="
    report_puts "$when max_fanout_violation_count"
    report_puts "--------------------------------------------------------------------------"
    report_puts "max fanout violation count [sta::max_fanout_violation_count]"

    report_puts "\n=========================================================================="
    report_puts "$when max_cap_violation_count"
    report_puts "--------------------------------------------------------------------------"
    report_puts "max cap violation count [sta::max_capacitance_violation_count]"

    report_puts "\n=========================================================================="
    report_puts "$when setup_violation_count"
    report_puts "--------------------------------------------------------------------------"
    report_puts "setup violation count [sta::endpoint_violation_count max]"

    report_puts "\n=========================================================================="
    report_puts "$when hold_violation_count"
    report_puts "--------------------------------------------------------------------------"
    report_puts "hold violation count [sta::endpoint_violation_count min]"

    set critical_path [lindex [find_timing_paths -sort_by_slack] 0]
    if { $critical_path != "" } {
      set path_delay [sta::format_time [[$critical_path path] arrival] 4]
      set path_slack [sta::format_time [[$critical_path path] slack] 4]
    } else {
      set path_delay -1
      set path_slack 0
    }

    if { [llength [all_registers]] != 0 } {
      report_puts "\n=========================================================================="
      report_puts "$when report_checks -path_delay max reg to reg"
      report_puts "--------------------------------------------------------------------------"
      report_checks -path_delay max -from [all_registers] -to [all_registers] \
        -format full_clock_expanded >> $filename
      report_puts "\n=========================================================================="
      report_puts "$when report_checks -path_delay min reg to reg"
      report_puts "--------------------------------------------------------------------------"
      report_checks -path_delay min -from [all_registers] -to [all_registers] \
        -format full_clock_expanded >> $filename

      set inp_to_reg_critical_path \
        [lindex [find_timing_paths -path_delay max -from [all_inputs] -to [all_registers]] 0]
      if { $inp_to_reg_critical_path != "" } {
        set target_clock_latency_max \
          [sta::format_time [$inp_to_reg_critical_path target_clk_delay] 4]
      } else {
        set target_clock_latency_max 0
      }


      set inp_to_reg_critical_path [lindex \
        [find_timing_paths -path_delay min -from [all_inputs] -to [all_registers]] 0]
      if { $inp_to_reg_critical_path != "" } {
        set target_clock_latency_min \
          [sta::format_time [$inp_to_reg_critical_path target_clk_delay] 4]
        set source_clock_latency [sta::format_time [$inp_to_reg_critical_path source_clk_latency] 4]
      } else {
        set target_clock_latency_min 0
        set source_clock_latency 0
      }

      report_puts "\n=========================================================================="
      report_puts "$when critical path target clock latency max path"
      report_puts "--------------------------------------------------------------------------"
      report_puts "$target_clock_latency_max"

      report_puts "\n=========================================================================="
      report_puts "$when critical path target clock latency min path"
      report_puts "--------------------------------------------------------------------------"
      report_puts "$target_clock_latency_min"

      report_puts "\n=========================================================================="
      report_puts "$when critical path source clock latency min path"
      report_puts "--------------------------------------------------------------------------"
      report_puts "$source_clock_latency"
    } else {
      puts "No registers in design"
    }
    # end if all_registers

    report_puts "\n=========================================================================="
    report_puts "$when critical path delay"
    report_puts "--------------------------------------------------------------------------"
    report_puts "$path_delay"

    report_puts "\n=========================================================================="
    report_puts "$when critical path slack"
    report_puts "--------------------------------------------------------------------------"
    report_puts "$path_slack"

    report_puts "\n=========================================================================="
    report_puts "$when slack div critical path delay"
    report_puts "--------------------------------------------------------------------------"
    report_puts "[format "%4f" [expr $path_slack / $path_delay * 100]]"
  }

  report_puts "\n=========================================================================="
  report_puts "$when report_power"
  report_puts "--------------------------------------------------------------------------"
  report_power_with_inputs $filename

  # TODO these only work to stdout, whereas we want to append to the $filename
  puts "\n=========================================================================="
  puts "$when report_design_area"
  puts "--------------------------------------------------------------------------"
  report_design_area
  report_design_area_metrics
  pin3d_capture_metrics
}

# IO layers become known only after pin placement. "off" means unmeasured.
proc report_floorplan_metrics {stage} {
  if {[_pin3d_metric_report_mode] eq "off"} { return }
  report_cross_tier_snapshot [file join $::env(LOG_DIR) "${stage}.nets"] -label $stage
}

# Placement diagnostics belong here, not in each die's control script.
# The default only reports standard metrics after each logical phase.
# A summary/full debug run also saves phase-level tier topology changes.
proc report_placement_metrics {phase point} {
  if {$point eq "after" && ![env_var_equals SKIP_REPORT_METRICS 1]} {
    estimate_parasitics -placement
    report_metrics 3 $phase [expr {$phase ni {initial global_place}}] false
  }
  report_placement_diagnostics $phase $point [file join $::env(REPORTS_DIR) "3_${phase}"]
}

# Preserve the old log names for the mixed-flow drivers.
proc report_legacy_tier_diagnostics {phase point} {
  report_placement_diagnostics $phase $point [file join $::env(LOG_DIR) $phase] -legacy
}

proc report_placement_diagnostics {phase point prefix {layout ""}} {
  set cross "${prefix}.cross_tier"
  if {$layout eq "-legacy"} { set cross $prefix }
  set mode [_pin3d_metric_report_mode]
  if {$mode eq "off"} {
    return
  }

  if {$point eq "before"} {
    report_cross_tier_snapshot ${cross}.before.nets -label "$phase before"
    report_mixed_fanout_snapshot ${prefix}.mixed_fanout.before.nets -label "$phase before"
  } else {
    report_cross_tier_transition ${prefix}.cross_tier.summary.rpt \
      ${cross}.before.nets ${cross}.after.nets -label $phase
    report_mixed_fanout_transition ${prefix}.mixed_fanout.summary.rpt \
      ${prefix}.mixed_fanout.before.nets ${prefix}.mixed_fanout.after.nets -label $phase
    if {$mode eq "full"} {
      report_cross_tier_delta_attribution ${prefix}.cross_tier.delta.rpt \
        ${cross}.before.nets ${cross}.after.nets -label $phase
    }
  }
}

# CTS cross-tier diagnostics are independent of the standard timing report.
# phase = cts | cts_post; point = before | after.
proc report_cts_metrics {phase point} {
  if {$point eq "after"} {
    pin3d_metrics_invalidate_cache
  }
  set mode [_pin3d_metric_report_mode]
  if {$mode eq "off"} {
    return
  }

  set prefix [file join $::env(LOG_DIR) $phase]
  if {$point eq "before"} {
    report_cross_tier_snapshot ${prefix}.before.nets -label "$phase before"
    report_mixed_fanout_snapshot ${prefix}.mixed_fanout.before.nets -label "$phase before"
    report_cross_tier_snapshot ${prefix}.clock.before.nets -label "$phase clock before" -clock_only 1
  } else {
    report_cross_tier_transition ${prefix}.cross_tier.summary.rpt \
      ${prefix}.before.nets ${prefix}.after.nets -label $phase
    report_mixed_fanout_transition ${prefix}.mixed_fanout.summary.rpt \
      ${prefix}.mixed_fanout.before.nets ${prefix}.mixed_fanout.after.nets -label $phase
    if {$mode eq "full"} {
      report_cross_tier_delta_attribution ${prefix}.cross_tier.delta.rpt \
        ${prefix}.before.nets ${prefix}.after.nets -label $phase
    }
    report_cross_tier_transition ${prefix}.clock.cross_tier.summary.rpt \
      ${prefix}.clock.before.nets ${prefix}.clock.after.nets -label "$phase clock" -clock_only 1
  }
}

# Detailed routing's cross-tier snapshots are debug reports, not stage IO.
# Keep their existing names for summary/full runs; default mode is off.
proc report_detailed_route_metrics {point} {
  if {$point eq "after"} {
    pin3d_metrics_invalidate_cache
  }
  if {[_pin3d_metric_report_mode] eq "off"} {
    return
  }

  set prefix [file join $::env(LOG_DIR) 5_route]
  foreach {suffix label clock_only} {"" route 0 .clock "route clock" 1} {
    set root "${prefix}${suffix}"
    if {$point eq "before"} {
      report_cross_tier_snapshot ${root}.before.nets -label "$label before" -clock_only $clock_only
    } else {
      report_cross_tier_transition ${root}.cross_tier.summary.rpt \
        ${root}.before.nets ${root}.after.nets -label $label -clock_only $clock_only
    }
  }
}

# Final summaries always include cross-tier counts. Upgrade off to summary
# for this call only, without changing the workflow's debug report settings.
proc report_final_cross_tier_metrics {report_path summary_path} {
  set mode [_pin3d_metric_report_mode]
  if {$mode eq "off"} {
    set mode summary
  }
  set stats [extract_cross_tier_net_stats $report_path -mode $mode]
  set brief [_cross_tier_stats_brief $stats]
  puts "INFO(OR): cross-tier snapshot final mode=$mode $brief"
  set summary [open $summary_path w]
  try {
    puts $summary $brief
    foreach key {cross_tier_all inter_tier_nets same_tier_io_nets upper_bottom upper_io bottom_io upper_bottom_io unknown} {
      puts $summary "$key [dict get $stats $key]"
    }
  } finally {
    close $summary
  }
  return $stats
}
