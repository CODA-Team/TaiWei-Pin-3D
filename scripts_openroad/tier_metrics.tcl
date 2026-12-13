# tier_metrics.tcl
# Compute and report cross-tier and mixed-fanout snapshots.

if {![info exists ::pin3d_metric_snapshot_epoch]} {
  set ::pin3d_metric_snapshot_epoch 0
}
array unset ::pin3d_metric_snapshot_cache
array set ::pin3d_metric_snapshot_cache {}
array unset ::pin3d_metric_report_cache
array set ::pin3d_metric_report_cache {}
array unset ::pin3d_clock_net_name_cache
array set ::pin3d_clock_net_name_cache {}
array unset ::pin3d_clock_propagation_graph_cache
array set ::pin3d_clock_propagation_graph_cache {}

proc _pin3d_metric_report_mode {} {
  if {[info exists ::env(PIN3D_SKIP_HEAVY_METRIC_REPORTS)]} {
    set skip_flag $::env(PIN3D_SKIP_HEAVY_METRIC_REPORTS)
    if {$skip_flag ni {0 false FALSE off OFF no NO ""}} {
      return "off"
    }
  }

  set mode "off"
  if {[info exists ::env(PIN3D_METRIC_REPORT_MODE)] && $::env(PIN3D_METRIC_REPORT_MODE) ne ""} {
    set mode [string tolower $::env(PIN3D_METRIC_REPORT_MODE)]
  }

  switch -- $mode {
    full -
    detail {
      return "full"
    }
    summary -
    stats -
    fast {
      return "summary"
    }
    off -
    none -
    skip {
      return "off"
    }
    default {
      return "full"
    }
  }
}

proc pin3d_metrics_invalidate_cache {} {
  if {![info exists ::pin3d_metric_snapshot_epoch]} {
    set ::pin3d_metric_snapshot_epoch 0
  }
  incr ::pin3d_metric_snapshot_epoch
}

proc _pin3d_metric_snapshot_cache_key {clock_only sdc_path} {
  if {![info exists ::pin3d_metric_snapshot_epoch]} {
    set ::pin3d_metric_snapshot_epoch 0
  }
  return [format "%d|%d|%s" $::pin3d_metric_snapshot_epoch $clock_only $sdc_path]
}

proc _pin3d_metric_report_cache_get {report_path kind} {
  if {$report_path eq "" || ![info exists ::pin3d_metric_report_cache($report_path)]} {
    return ""
  }
  set entry $::pin3d_metric_report_cache($report_path)
  if {[dict get $entry kind] ne $kind} {
    return ""
  }
  return [dict get $entry snapshot]
}

proc _pin3d_metric_report_cache_put {report_path kind snapshot} {
  if {$report_path eq ""} {
    return
  }
  set ::pin3d_metric_report_cache($report_path) [dict create kind $kind snapshot $snapshot]
}

source [file join [file dirname [info script]] .. util cross_tier_metrics.tcl]

proc _mixed_fanout_category_from_presence {has_upper has_bottom has_io has_unknown} {
  if {$has_unknown} {
    return "Unknown_Tier"
  }
  if {$has_upper && $has_bottom && $has_io} {
    return "Upper_Bottom_IO"
  }
  if {$has_upper && $has_bottom} {
    return "Upper_Bottom"
  }
  return ""
}

proc _build_tier_metric_snapshot {args} {
  array set opt {
    -clock_only 0
    -sdc_path ""
    -mode ""
  }
  if {([llength $args] % 2) != 0} {
    error "_build_tier_metric_snapshot: args must be key-value pairs, got: $args"
  }
  foreach {k v} $args {
    if {![info exists opt($k)]} {
      error "_build_tier_metric_snapshot: unknown option $k"
    }
    set opt($k) $v
  }

  set report_mode $opt(-mode)
  if {$report_mode eq ""} {
    set report_mode [_pin3d_metric_report_mode]
  }
  set cache_key [list [_pin3d_metric_snapshot_cache_key $opt(-clock_only) $opt(-sdc_path)] $report_mode]
  if {[info exists ::pin3d_metric_snapshot_cache($cache_key)]} {
    return $::pin3d_metric_snapshot_cache($cache_key)
  }

  if {$report_mode eq "off"} {
    set empty_snapshot [dict create \
      mode $report_mode \
      clock_only $opt(-clock_only) \
      cross_entries [dict create] \
      mixed_entries [dict create] \
      cross_stats [dict create \
        cross_tier_all 0 \
        inter_tier_nets 0 \
        same_tier_io_nets 0 \
        upper_bottom 0 \
        upper_io 0 \
        bottom_io 0 \
        upper_bottom_io 0 \
        unknown 0] \
      mixed_stats [dict create \
        mixed_fanout_all 0 \
        upper_bottom 0 \
        upper_bottom_io 0 \
        unknown 0]]
    set ::pin3d_metric_snapshot_cache($cache_key) $empty_snapshot
    return $empty_snapshot
  }

  array set cross_counts {
    Upper_Bottom    0
    Upper_IO        0
    Bottom_IO       0
    Upper_Bottom_IO 0
    Unknown_Tier    0
  }

  set mixed_total 0
  array set mixed_counts {
    Upper_Bottom    0
    Upper_Bottom_IO 0
    Unknown_Tier    0
  }

  set cross_entries [dict create]
  set mixed_entries [dict create]
  set collect_entries [expr {$report_mode eq "full"}]
  array set clock_net_lookup {}
  if {$opt(-clock_only)} {
    foreach clock_net_name [_clock_net_name_set $opt(-sdc_path)] {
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
    if {$opt(-clock_only) && ![info exists clock_net_lookup($net_name)]} {
      continue
    }

    lassign [tier_net_structural_presence_detail_counts $net] upper_count bottom_count io_count unknown_count
    set cross_type [::tier_metrics::category $upper_count $bottom_count $io_count $unknown_count]
    if {$cross_type ne ""} {
      incr cross_counts($cross_type)
      if {$collect_entries && $cross_type in {Upper_Bottom Upper_Bottom_IO}} {
        dict set cross_entries $net_name $cross_type
      }
    }

    lassign [tier_net_mixed_fanout_detail_counts $net] upper_count bottom_count io_count unknown_count
    set mixed_type [_mixed_fanout_category_from_presence \
      [expr {$upper_count > 0}] \
      [expr {$bottom_count > 0}] \
      [expr {$io_count > 0}] \
      [expr {$unknown_count > 0}]]
    if {$mixed_type ne ""} {
      if {$mixed_type ne "Unknown_Tier"} {
        incr mixed_total
      }
      incr mixed_counts($mixed_type)
      if {$collect_entries} {
        dict set mixed_entries $net_name $mixed_type
      }
    }
  }

  set snapshot [dict create \
    mode $report_mode \
    clock_only $opt(-clock_only) \
    cross_entries $cross_entries \
    mixed_entries $mixed_entries \
    cross_stats [::tier_metrics::stats cross_counts] \
    mixed_stats [dict create \
      mixed_fanout_all $mixed_total \
      upper_bottom $mixed_counts(Upper_Bottom) \
      upper_bottom_io $mixed_counts(Upper_Bottom_IO) \
      unknown $mixed_counts(Unknown_Tier)]]
  set ::pin3d_metric_snapshot_cache($cache_key) $snapshot
  return $snapshot
}

proc _cross_tier_report_lines_from_snapshot {snapshot} {
  set mode [dict get $snapshot mode]
  set stats [dict get $snapshot cross_stats]
  set entries [dict get $snapshot cross_entries]
  set report_lines [list "# Cross-Tier Net Report"]
  if {$mode eq "full"} {
    lappend report_lines [format "%-40s | %s" "Net Name" "Type"]
    lappend report_lines "-----------------------------------------|------------------"
    foreach net_name [lsort [dict keys $entries]] {
      lappend report_lines [format "%-40s | %s" $net_name [dict get $entries $net_name]]
    }
  } elseif {$mode eq "summary"} {
    lappend report_lines "# detail_omitted 1"
    lappend report_lines "# report_mode summary"
  } else {
    lappend report_lines "# detail_omitted 1"
    lappend report_lines "# report_mode off"
  }
  lappend report_lines {*}[::tier_metrics::summary_lines $stats]
  return $report_lines
}

proc _mixed_fanout_report_lines_from_snapshot {snapshot} {
  set mode [dict get $snapshot mode]
  set stats [dict get $snapshot mixed_stats]
  set entries [dict get $snapshot mixed_entries]
  set report_lines [list "# Mixed-Fanout Net Report"]
  if {$mode eq "full"} {
    lappend report_lines [format "%-40s | %s" "Net Name" "Type"]
    lappend report_lines "-----------------------------------------|------------------"
    foreach net_name [lsort [dict keys $entries]] {
      lappend report_lines [format "%-40s | %s" $net_name [dict get $entries $net_name]]
    }
  } elseif {$mode eq "summary"} {
    lappend report_lines "# detail_omitted 1"
    lappend report_lines "# report_mode summary"
  } else {
    lappend report_lines "# detail_omitted 1"
    lappend report_lines "# report_mode off"
  }
  lappend report_lines ""
  lappend report_lines [format "Total Mixed-Fanout Nets: %d" [dict get $stats mixed_fanout_all]]
  lappend report_lines "Category Totals:"
  foreach key {Upper_Bottom Upper_Bottom_IO Unknown_Tier} {
    if {$key eq "Upper_Bottom"} {
      set value [dict get $stats upper_bottom]
    } elseif {$key eq "Upper_Bottom_IO"} {
      set value [dict get $stats upper_bottom_io]
    } else {
      set value [dict get $stats unknown]
    }
    lappend report_lines [format "  %-18s %d" $key $value]
  }
  return $report_lines
}

proc _write_tier_metric_report {report_path lines} {
  if {$report_path eq ""} {
    return
  }
  set fh [open $report_path w]
  foreach line $lines {
    puts $fh $line
  }
  close $fh
}

proc extract_cross_tier_net_stats {list_rpt_path args} {
  array set opt {
    -clock_only 0
    -mode ""
  }
  if {([llength $args] % 2) != 0} {
    error "extract_cross_tier_nets: args must be key-value pairs, got: $args"
  }
  foreach {k v} $args {
    if {![info exists opt($k)]} {
      error "extract_cross_tier_nets: unknown option $k"
    }
    set opt($k) $v
  }
  set snapshot [_build_tier_metric_snapshot -clock_only $opt(-clock_only) -mode $opt(-mode)]
  _write_tier_metric_report $list_rpt_path [_cross_tier_report_lines_from_snapshot $snapshot]
  _pin3d_metric_report_cache_put $list_rpt_path cross_tier $snapshot
  return [dict get $snapshot cross_stats]
}

proc extract_mixed_fanout_net_stats {list_rpt_path args} {
  array set opt {
    -clock_only 0
  }
  if {([llength $args] % 2) != 0} {
    error "extract_mixed_fanout_net_stats: args must be key-value pairs, got: $args"
  }
  foreach {k v} $args {
    if {![info exists opt($k)]} {
      error "extract_mixed_fanout_net_stats: unknown option $k"
    }
    set opt($k) $v
  }
  set snapshot [_build_tier_metric_snapshot -clock_only $opt(-clock_only)]
  _write_tier_metric_report $list_rpt_path [_mixed_fanout_report_lines_from_snapshot $snapshot]
  _pin3d_metric_report_cache_put $list_rpt_path mixed_fanout $snapshot
  return [dict get $snapshot mixed_stats]
}

proc extract_cross_tier_nets {list_rpt_path args} {
  return [dict get [extract_cross_tier_net_stats $list_rpt_path {*}$args] cross_tier_all]
}

proc net_has_mixed_fanout {net_ptr} {
  lassign [tier_net_mixed_fanout_detail_counts $net_ptr] upper_count bottom_count io_count unknown_count
  set category [_mixed_fanout_category_from_presence \
    [expr {$upper_count > 0}] \
    [expr {$bottom_count > 0}] \
    [expr {$io_count > 0}] \
    [expr {$unknown_count > 0}]]
  return [expr {$category ne ""}]
}

proc _cross_tier_stats_brief {stats} {
  return [format "all=%d UB=%d UIO=%d BIO=%d UBIO=%d UNK=%d" \
    [dict get $stats cross_tier_all] \
    [dict get $stats upper_bottom] \
    [dict get $stats upper_io] \
    [dict get $stats bottom_io] \
    [dict get $stats upper_bottom_io] \
    [dict get $stats unknown]]
}

proc _mixed_fanout_stats_brief {stats} {
  return [format "all=%d UB=%d UBIO=%d UNK=%d" \
    [dict get $stats mixed_fanout_all] \
    [dict get $stats upper_bottom] \
    [dict get $stats upper_bottom_io] \
    [dict get $stats unknown]]
}

proc _read_cross_tier_report_stats {report_path} {
  if {$report_path eq "" || ![file exists $report_path]} {
    return ""
  }
  set cached_snapshot [_pin3d_metric_report_cache_get $report_path cross_tier]
  if {$cached_snapshot ne ""} {
    return [dict get $cached_snapshot cross_stats]
  }

  set stats [dict create \
    cross_tier_all 0 \
    upper_bottom 0 \
    upper_io 0 \
    bottom_io 0 \
    upper_bottom_io 0 \
    unknown 0]

  set fh [open $report_path r]
  while {[gets $fh line] >= 0} {
    if {[regexp {^Total Cross-Tier Nets:\s+([0-9]+)} $line -> value]} {
      dict set stats cross_tier_all $value
      continue
    }
    if {[regexp {^\s*Upper_Bottom\s+([0-9]+)} $line -> value]} {
      dict set stats upper_bottom $value
      continue
    }
    if {[regexp {^\s*Upper_IO\s+([0-9]+)} $line -> value]} {
      dict set stats upper_io $value
      continue
    }
    if {[regexp {^\s*Bottom_IO\s+([0-9]+)} $line -> value]} {
      dict set stats bottom_io $value
      continue
    }
    if {[regexp {^\s*Upper_Bottom_IO\s+([0-9]+)} $line -> value]} {
      dict set stats upper_bottom_io $value
      continue
    }
    if {[regexp {^\s*Unknown_Tier\s+([0-9]+)} $line -> value]} {
      dict set stats unknown $value
      continue
    }
  }
  close $fh
  return $stats
}

proc _read_mixed_fanout_report_stats {report_path} {
  if {$report_path eq "" || ![file exists $report_path]} {
    return ""
  }
  set cached_snapshot [_pin3d_metric_report_cache_get $report_path mixed_fanout]
  if {$cached_snapshot ne ""} {
    return [dict get $cached_snapshot mixed_stats]
  }

  set stats [dict create \
    mixed_fanout_all 0 \
    upper_bottom 0 \
    upper_bottom_io 0 \
    unknown 0]

  set fh [open $report_path r]
  while {[gets $fh line] >= 0} {
    if {[regexp {^Total Mixed-Fanout Nets:\s+([0-9]+)} $line -> value]} {
      dict set stats mixed_fanout_all $value
      continue
    }
    if {[regexp {^\s*Upper_Bottom\s+([0-9]+)} $line -> value]} {
      dict set stats upper_bottom $value
      continue
    }
    if {[regexp {^\s*Upper_Bottom_IO\s+([0-9]+)} $line -> value]} {
      dict set stats upper_bottom_io $value
      continue
    }
    if {[regexp {^\s*Unknown_Tier\s+([0-9]+)} $line -> value]} {
      dict set stats unknown $value
      continue
    }
  }
  close $fh
  return $stats
}

proc report_cross_tier_snapshot {report_path args} {
  array set opt {
    -label ""
    -clock_only 0
    -quiet 0
  }
  if {([llength $args] % 2) != 0} {
    error "report_cross_tier_snapshot: args must be key-value pairs, got: $args"
  }
  foreach {k v} $args {
    if {![info exists opt($k)]} {
      error "report_cross_tier_snapshot: unknown option $k"
    }
    set opt($k) $v
  }

  set stats [extract_cross_tier_net_stats $report_path -clock_only $opt(-clock_only)]
  if {!$opt(-quiet)} {
    set label $opt(-label)
    if {$label eq ""} {
      set label [file tail $report_path]
    }
    puts "INFO(OR): cross-tier snapshot $label mode=[_pin3d_metric_report_mode] [_cross_tier_stats_brief $stats]"
  }
  return $stats
}

proc report_mixed_fanout_snapshot {report_path args} {
  array set opt {
    -label ""
    -clock_only 0
    -quiet 0
  }
  if {([llength $args] % 2) != 0} {
    error "report_mixed_fanout_snapshot: args must be key-value pairs, got: $args"
  }
  foreach {k v} $args {
    if {![info exists opt($k)]} {
      error "report_mixed_fanout_snapshot: unknown option $k"
    }
    set opt($k) $v
  }

  set stats [extract_mixed_fanout_net_stats $report_path -clock_only $opt(-clock_only)]
  if {!$opt(-quiet)} {
    set label $opt(-label)
    if {$label eq ""} {
      set label [file tail $report_path]
    }
    puts "INFO(OR): mixed-fanout snapshot $label mode=[_pin3d_metric_report_mode] [_mixed_fanout_stats_brief $stats]"
  }
  return $stats
}

proc report_cross_tier_transition {summary_path before_report after_report args} {
  array set opt {
    -label ""
    -clock_only 0
    -quiet 0
  }
  if {([llength $args] % 2) != 0} {
    error "report_cross_tier_transition: args must be key-value pairs, got: $args"
  }
  foreach {k v} $args {
    if {![info exists opt($k)]} {
      error "report_cross_tier_transition: unknown option $k"
    }
    set opt($k) $v
  }

  set before_stats [_read_cross_tier_report_stats $before_report]
  if {$before_stats eq ""} {
    set before_stats [report_cross_tier_snapshot $before_report -label "${opt(-label)} before" -clock_only $opt(-clock_only) -quiet $opt(-quiet)]
  } elseif {!$opt(-quiet)} {
    puts "INFO(OR): cross-tier snapshot ${opt(-label)} before [_cross_tier_stats_brief $before_stats]"
  }
  set after_stats  [report_cross_tier_snapshot $after_report  -label "${opt(-label)} after"  -clock_only $opt(-clock_only) -quiet $opt(-quiet)]

  if {!$opt(-quiet)} {
    set before_all [dict get $before_stats cross_tier_all]
    set after_all [dict get $after_stats cross_tier_all]
    puts "INFO(OR): cross-tier transition $opt(-label) before=$before_all after=$after_all delta=[expr {$after_all - $before_all}]"
  }

  if {$summary_path ne ""} {
    set fh [open $summary_path w]
    puts $fh [format "label %s" $opt(-label)]
    puts $fh [format "clock_only %d" $opt(-clock_only)]
    foreach {tag stats} [list before $before_stats after $after_stats] {
      puts $fh "$tag [_cross_tier_stats_brief $stats]"
      puts $fh [format "%s_cross_tier_all %d" $tag [dict get $stats cross_tier_all]]
      puts $fh [format "%s_upper_bottom %d" $tag [dict get $stats upper_bottom]]
      puts $fh [format "%s_upper_io %d" $tag [dict get $stats upper_io]]
      puts $fh [format "%s_bottom_io %d" $tag [dict get $stats bottom_io]]
      puts $fh [format "%s_upper_bottom_io %d" $tag [dict get $stats upper_bottom_io]]
      puts $fh [format "%s_unknown %d" $tag [dict get $stats unknown]]
    }
    puts $fh [format "delta_cross_tier_all %d" [expr {[dict get $after_stats cross_tier_all] - [dict get $before_stats cross_tier_all]}]]
    close $fh
  }

  return [dict create before $before_stats after $after_stats]
}

proc report_mixed_fanout_transition {summary_path before_report after_report args} {
  array set opt {
    -label ""
    -clock_only 0
    -quiet 0
  }
  if {([llength $args] % 2) != 0} {
    error "report_mixed_fanout_transition: args must be key-value pairs, got: $args"
  }
  foreach {k v} $args {
    if {![info exists opt($k)]} {
      error "report_mixed_fanout_transition: unknown option $k"
    }
    set opt($k) $v
  }

  set before_stats [_read_mixed_fanout_report_stats $before_report]
  if {$before_stats eq ""} {
    set before_stats [report_mixed_fanout_snapshot $before_report -label "${opt(-label)} before" -clock_only $opt(-clock_only) -quiet $opt(-quiet)]
  } elseif {!$opt(-quiet)} {
    puts "INFO(OR): mixed-fanout snapshot ${opt(-label)} before [_mixed_fanout_stats_brief $before_stats]"
  }
  set after_stats [report_mixed_fanout_snapshot $after_report -label "${opt(-label)} after" -clock_only $opt(-clock_only) -quiet $opt(-quiet)]

  if {!$opt(-quiet)} {
    set before_all [dict get $before_stats mixed_fanout_all]
    set after_all [dict get $after_stats mixed_fanout_all]
    puts "INFO(OR): mixed-fanout transition $opt(-label) before=$before_all after=$after_all delta=[expr {$after_all - $before_all}]"
  }

  if {$summary_path ne ""} {
    set fh [open $summary_path w]
    puts $fh [format "label %s" $opt(-label)]
    puts $fh [format "clock_only %d" $opt(-clock_only)]
    foreach {tag stats} [list before $before_stats after $after_stats] {
      puts $fh "$tag [_mixed_fanout_stats_brief $stats]"
      puts $fh [format "%s_mixed_fanout_all %d" $tag [dict get $stats mixed_fanout_all]]
      puts $fh [format "%s_upper_bottom %d" $tag [dict get $stats upper_bottom]]
      puts $fh [format "%s_upper_bottom_io %d" $tag [dict get $stats upper_bottom_io]]
      puts $fh [format "%s_unknown %d" $tag [dict get $stats unknown]]
    }
    puts $fh [format "delta_mixed_fanout_all %d" [expr {[dict get $after_stats mixed_fanout_all] - [dict get $before_stats mixed_fanout_all]}]]
    close $fh
  }

  return [dict create before $before_stats after $after_stats]
}

proc _read_cross_tier_list_entries {report_path} {
  set entries [dict create]
  if {$report_path eq "" || ![file exists $report_path]} {
    return $entries
  }
  set cached_snapshot [_pin3d_metric_report_cache_get $report_path cross_tier]
  if {$cached_snapshot ne ""} {
    return [dict get $cached_snapshot cross_entries]
  }

  set fh [open $report_path r]
  while {[gets $fh line] >= 0} {
    if {[regexp {^\s*Net Name\s+\|\s+Type} $line]} {
      continue
    }
    if {[regexp {^-+} $line]} {
      continue
    }
    if {[regexp {^(.+?)\s+\|\s+(\S+)\s*$} $line -> net_name net_type]} {
      if {$net_type in {Upper_IO Bottom_IO Unknown_Tier}} { continue }
      set trimmed_name [string trim $net_name]
      if {$trimmed_name ne "" && $trimmed_name ne "# Cross-Tier Net Report"} {
        dict set entries $trimmed_name $net_type
      }
    }
  }
  close $fh
  return $entries
}

proc _list_minus {lhs rhs} {
  array set rhs_lookup {}
  foreach item $rhs {
    set rhs_lookup($item) 1
  }
  set out {}
  foreach item $lhs {
    if {![info exists rhs_lookup($item)]} {
      lappend out $item
    }
  }
  return [lsort -unique $out]
}

proc report_cross_tier_delta_attribution {summary_path before_report after_report args} {
  array set opt {
    -label ""
    -quiet 0
  }
  if {([llength $args] % 2) != 0} {
    error "report_cross_tier_delta_attribution: args must be key-value pairs, got: $args"
  }
  foreach {k v} $args {
    if {![info exists opt($k)]} {
      error "report_cross_tier_delta_attribution: unknown option $k"
    }
    set opt($k) $v
  }

  set before_entries [_read_cross_tier_list_entries $before_report]
  set after_entries [_read_cross_tier_list_entries $after_report]
  set before_names [lsort [dict keys $before_entries]]
  set after_names [lsort [dict keys $after_entries]]
  set added_names [_list_minus $after_names $before_names]
  set removed_names [_list_minus $before_names $after_names]

  array set clock_net_lookup {}
  foreach clock_net_name [_clock_net_name_set] {
    set clock_net_lookup($clock_net_name) 1
  }
  set after_clock_related 0
  set after_data_related 0
  foreach net_name $after_names {
    if {[info exists clock_net_lookup($net_name)]} {
      incr after_clock_related
    } else {
      incr after_data_related
    }
  }

  set added_clock 0
  foreach net_name $added_names {
    if {[info exists clock_net_lookup($net_name)]} { incr added_clock }
  }
  set added_data [expr {[llength $added_names] - $added_clock}]

  set counts [dict create \
    before_cross_tier_nets [llength $before_names] \
    after_cross_tier_nets [llength $after_names] \
    added_cross_tier_nets [llength $added_names] \
    removed_cross_tier_nets [llength $removed_names] \
    after_clock_cross_tier_nets $after_clock_related \
    after_data_cross_tier_nets $after_data_related \
    added_clock_cross_tier_nets $added_clock \
    added_data_cross_tier_nets $added_data]
  if {$summary_path ne ""} {
    set fh [open $summary_path w]
    puts $fh "label $opt(-label)"
    dict for {name value} $counts { puts $fh "$name $value" }
    foreach net_name [lrange $added_names 0 19] { puts $fh "added_sample $net_name" }
    close $fh
  }
  if {!$opt(-quiet)} {
    puts "INFO(OR): cross-tier attribution $opt(-label) added=[llength $added_names] added_clock=$added_clock added_data=$added_data"
  }
  return $counts
}
