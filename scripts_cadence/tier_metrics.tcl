# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# tier_metrics.tcl | Cross-tier counts and optional stage diagnostics.
# Physical stages call cds_stage_metrics. Stage and final reports share the same counting rule.
source $::env(CADENCE_SCRIPTS_DIR)/tier_classification.tcl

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
      return "off"
    }
  }
}
# --------------------------
# Cross-tier reporting helpers
# --------------------------
source [file join [file dirname [info script]] .. util cross_tier_metrics.tcl]

proc _report_net_tier_presence {net_ptr} {
  set upper 0
  set bottom 0
  set unknown 0
  set ports [dbGet -e $net_ptr.terms]
  foreach term $ports {
    switch -- [tier_classify_term_ptr $term] {
      upper   { set upper 1 }
      bottom  { set bottom 1 }
      default { set unknown 1 }
    }
  }
  foreach pin [dbGet -e $net_ptr.instTerms] {
    switch -- [tier_classify_inst_term_ptr $pin] {
      upper   { set upper 1 }
      bottom  { set bottom 1 }
      default { set unknown 1 }
    }
  }
  return [list $upper $bottom [llength $ports] $unknown]
}

proc _report_clock_names {} {
  global extract_report_clock_names_cache
  if {[info exists extract_report_clock_names_cache]} {
    return $extract_report_clock_names_cache
  }
  set names {}
  if {![catch {set names [get_object_name [all_clocks]]} err]} {
    set extract_report_clock_names_cache [lsort -unique $names]
    return $extract_report_clock_names_cache
  }
  set extract_report_clock_names_cache {}
  return {}
}

proc _report_build_clock_name_lookup {} {
  global extract_report_clock_name_lookup_ready
  global extract_report_clock_name_lookup_cache

  if {[info exists extract_report_clock_name_lookup_ready] && $extract_report_clock_name_lookup_ready} {
    return
  }

  catch {array unset extract_report_clock_name_lookup_cache}
  foreach clock_name [_report_clock_names] {
    if {$clock_name ne ""} {
      set extract_report_clock_name_lookup_cache($clock_name) 1
    }
  }
  set extract_report_clock_name_lookup_ready 1
}

proc _report_is_clock_name {name} {
  global extract_report_clock_name_lookup_cache
  if {$name eq ""} {
    return 0
  }
  _report_build_clock_name_lookup
  return [info exists extract_report_clock_name_lookup_cache($name)]
}

proc _report_is_clock_pin_name {pin_name} {
  set short_name $pin_name
  if {[string first "/" $pin_name] >= 0} {
    set short_name [lindex [split $pin_name "/"] end]
  }

  foreach pattern {CLK CK CLKB CKB CLKN CKN CP GCLK SCLK} {
    if {[string match "${pattern}*" $short_name]} {
      return 1
    }
  }
  return 0
}

proc _report_is_clock_inst_term {inst_term} {
  if {![catch {set inst_term_name [dbGet $inst_term.name]}]} {
    if {[_report_is_clock_pin_name $inst_term_name]} {
      return 1
    }
  }
  return 0
}

proc _report_is_clock_net_ptr {net_ptr} {
  set net_name [dbGet $net_ptr.name]
  if {[_report_is_clock_name $net_name]} {
    return 1
  }

  foreach inst_term [dbGet -e $net_ptr.instTerms] {
    if {[_report_is_clock_inst_term $inst_term]} {
      return 1
    }
  }

  foreach term [dbGet -e $net_ptr.terms] {
    set term_name [dbGet $term.name]
    if {[_report_is_clock_name $term_name]} {
      return 1
    }
  }

  return 0
}

# --------------------------
# The detail list contains only crossings. Category totals also show local IO
# and unresolved tiers. The optional clock filter runs before classification.
proc extract_cross_tier_net_stats {list_rpt_path args} {
  array set opt {
    -clock_only 0
    -mode {}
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

  set report_mode $opt(-mode)
  if {$report_mode eq ""} { set report_mode [_pin3d_metric_report_mode] }
  set emit_detail [expr {$report_mode eq "full"}]
  set emit_report [expr {$report_mode ne "off"}]

  array set category_counts {
    Upper_Bottom    0
    Upper_IO        0
    Bottom_IO       0
    Upper_Bottom_IO 0
    Unknown_Tier    0
  }

  set report_lines [list]
  if {$opt(-clock_only)} {
    lappend report_lines "# Clock-Only Cross-Tier Net Report"
  } else {
    lappend report_lines "# Cross-Tier Net Report"
  }
  if {$emit_detail} {
    lappend report_lines [format "%-40s | %s" "Net Name" "Type"]
    lappend report_lines "-----------------------------------------|------------------"
  } else {
    lappend report_lines "# detail_omitted 1"
    lappend report_lines [format "# report_mode %s" [expr {$report_mode eq "off" ? "off" : "summary"}]]
  }

  foreach net [dbGet -e top.nets] {
    if {[dbGet $net.isPwrOrGnd]} { continue }
    if {$opt(-clock_only) && ![_report_is_clock_net_ptr $net]} {
      continue
    }

    set type [::tier_metrics::category {*}[_report_net_tier_presence $net]]
    if {$type eq ""} { continue }
    incr category_counts($type)
    if {$emit_detail && $type in {Upper_Bottom Upper_Bottom_IO}} {
      lappend report_lines [format "%-40s | %s" [lindex [dbGet $net.name] 0] $type]
    }
  }

  set stats [::tier_metrics::stats category_counts]
  lappend report_lines {*}[::tier_metrics::summary_lines $stats]
  if {$list_rpt_path ne "" && $emit_report} {
    set fh [open $list_rpt_path w]
    foreach line $report_lines {
      puts $fh $line
    }
    close $fh
  }

  return $stats
}

# Optional stage diagnostics. Floorplan sizing and final metrics still call
# the counters directly because they depend on the computed value.
proc cds_stage_metrics {path args} {
  if {[_pin3d_metric_report_mode] eq "off"} { return }
  extract_cross_tier_nets $path {*}$args
}

# Keep netlist snapshots opt-in for detailed debug comparisons.
proc cds_debug_netlist {path} {
  if {[_pin3d_metric_report_mode] eq "full"} { cds::log_cmd saveNetlist $path }
}

proc extract_cross_tier_nets {list_rpt_path args} {
  set stats [extract_cross_tier_net_stats $list_rpt_path {*}$args]
  return [dict get $stats cross_tier_all]
}
