proc _or_capture_cmd_to_file {rpt script_body} {
  if {[llength [info commands redirect]] > 0} {
    redirect -file $rpt $script_body
  } else {
    set txt [uplevel 1 $script_body]
    set fh [open $rpt w]
    puts $fh $txt
    close $fh
  }
}

proc _parse_first_match {path regex} {
  if {![file exists $path]} {
    return ""
  }
  set fh [open $path r]
  set value ""
  while {[gets $fh line] >= 0} {
    if {[regexp -- $regex $line _ hit]} {
      set value $hit
      break
    }
  }
  close $fh
  return $value
}

proc _parse_total_power_from_finish_report {path} {
  return [_parse_first_match $path {^Total\s+\S+\s+\S+\s+\S+\s+(\S+)}]
}

proc _parse_wire_length_from_report {path} {
  if {![file exists $path]} {
    return ""
  }
  set fh [open $path r]
  set total 0.0
  set matched 0
  while {[gets $fh line] >= 0} {
    set trimmed [string trim $line]
    if {$trimmed eq ""} {
      continue
    }
    if {[regexp {^drt:\s+\S+\s+([0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)\s+\d+} $trimmed _ hit]} {
      set total [expr {$total + double($hit)}]
      set matched 1
    }
  }
  close $fh
  if {!$matched} {
    return ""
  }
  return [_format_decimal $total 2]
}

proc _metric_or_na {value {default "N/A"}} {
  if {$value eq ""} {
    return $default
  }
  return $value
}

proc _format_decimal {value {digits 6}} {
  if {$value eq ""} {
    return ""
  }
  if {[catch {set formatted [format "%.${digits}f" [expr {double($value)}]]}]} {
    return $value
  }
  regsub {(\.[0-9]*?)0+$} $formatted {\1} formatted
  regsub {\.$} $formatted {} formatted
  return $formatted
}

proc _dbu_per_micron {} {
  set db [ord::get_db]
  if {$db eq "NULL"} {
    return 0
  }
  set tech [odb::dbDatabase_getTech $db]
  if {$tech eq "NULL"} {
    return 0
  }
  return [odb::dbTech_getDbUnitsPerMicron $tech]
}

proc _collect_openroad_area_metrics {} {
  set block [ord::get_db_block]
  set dbu [_dbu_per_micron]
  if {$block eq "NULL" || $dbu <= 0} {
    return [list "" "" ""]
  }

  set core_area ""
  set core [$block getCoreArea]
  if {$core ne "NULL"} {
    set core_area [expr {
      double(([$core xMax] - [$core xMin]) * ([$core yMax] - [$core yMin])) / double($dbu * $dbu)
    }]
  }

  set std_cell_area 0.0
  set macro_area 0.0
  foreach inst [$block getInsts] {
    set master [$inst getMaster]
    if {$master eq "NULL"} {
      continue
    }
    set inst_area [expr {
      double([$master getWidth]) * double([$master getHeight]) / double($dbu * $dbu)
    }]
    set master_type [$master getType]
    if {$master_type eq "BLOCK"} {
      set macro_area [expr {$macro_area + $inst_area}]
    } elseif {$master_type eq "CORE"} {
      set std_cell_area [expr {$std_cell_area + $inst_area}]
    }
  }

  return [list \
    [_format_decimal $core_area] \
    [_format_decimal $std_cell_area] \
    [_format_decimal $macro_area]]
}

# Cache the cut layer test by master, then count each placed via once.
# A via master can have several cut rectangles or a technology-specific name.
proc _is_hb_via {via layer cache_name} {
  upvar 1 $cache_name cache
  if {![info exists cache($via)]} {
    set cache($via) 0
    foreach box [$via getBoxes] {
      set tech_layer [$box getTechLayer]
      if {$tech_layer ne "NULL" && [$tech_layer getName] eq $layer} {
        set cache($via) 1
        break
      }
    }
  }
  return $cache($via)
}

proc _count_hb_vias_from_openroad_db {} {
  set block [ord::get_db_block]
  if {$block eq "NULL"} { return "" }
  set layer [::tier_metrics::hb_layer]
  if {[[ord::get_db_tech] findLayer $layer] eq "NULL"} {
    error "HB cut layer '$layer' not found"
  }
  set total 0
  set decoder [odb::dbWireDecoder]
  foreach net [$block getNets] {
    # Include special wires (including supply vias) as well as regular wires.
    foreach swire [$net getSWires] {
      foreach box [$swire getWires] {
        if {![$box isVia]} { continue }
        set via [$box getTechVia]
        if {$via eq "NULL"} { set via [$box getBlockVia] }
        incr total [_is_hb_via $via $layer cache]
      }
    }
    set wire [$net getWire]
    if {$wire eq "NULL"} { continue }
    $decoder begin $wire
    while {1} {
      set opcode [$decoder next]
      if {$opcode == $odb::dbWireDecoder_END_DECODE} { break }
      if {$opcode == $odb::dbWireDecoder_TECH_VIA} {
        set via [$decoder getTechVia]
      } elseif {$opcode == $odb::dbWireDecoder_VIA} {
        set via [$decoder getVia]
      } else {
        continue
      }
      incr total [_is_hb_via $via $layer cache]
    }
  }
  return $total
}

# A DEF-only import has no native DRT violation count. A completed fresh
# checker pass with a DRT category and zero markers can certify a clean
# result for this checker. Nonzero marker counts can be capped.
proc pin3d_recheck_routed_def {reports} {
  set status [file join $reports 6_def_drc_status.txt]
  set report [file join $reports 6_def_drc.rpt]
  set fd [open $status w]
  puts $fd "unknown"
  close $fd
  if {![design_is_routed]} { error "The external DEF has unrouted nets" }
  set block [ord::get_db_block]
  set grid [$block getGCellGrid]
  if {![llength [info commands ::drt::check_drc]] || $grid in {"" NULL} ||
      [$grid getNumGridPatternsX] != 1 || [$grid getNumGridPatternsY] != 1} {
    puts "WARNING: DEF DRC unavailable without drt::check_drc and a regular GCELLGRID"
    return
  }
  drt::check_drc -output_file $report -marker_name TaiWeiDefCheck
  set category [$block findMarkerCategory TaiWeiDefCheck]
  if {$category in {"" NULL} || [$category getSource] ne "DRT" || ![file isfile $report]} {
    puts "WARNING: DEF DRC did not produce a verified marker category"
    return
  }
  set count [$category getMarkerCount]
  set fd [open $status w]
  if {$count == 0 && [file size $report] == 0} {
    puts $fd "DRT clean"
  } else {
    puts $fd "DRT markers $count"
    puts "WARNING: DEF DRC has markers, inspect $report"
  }
  close $fd
}

proc _count_route_drc_violations {path} {
  set recheck [file join [file dirname $path] 6_def_drc_status.txt]
  if {[file isfile $recheck]} {
    set fh [open $recheck r]
    set status [string trim [read $fh]]
    close $fh
    set report [file join [file dirname $path] 6_def_drc.rpt]
    if {$status eq "DRT clean" && [file isfile $report] && [file size $report] == 0} {
      return 0
    }
    return ""
  }
  # Mirror util/extract_eval_metrics.py. Marker reports are capped. Even
  # an empty one cannot establish a clean route from an external tool.
  set count_file "[file rootname $path]_count.txt"
  if {[file isfile $count_file]} {
    set fh [open $count_file r]
    set count [string trim [read $fh]]
    close $fh
    if {[regexp {^[0-9]+$} $count]} { return $count }
    return ""
  }
  if {![info exists ::env(LOG_DIR)]} { return "" }
  set route_log [file join $::env(LOG_DIR) "5_2_route.log"]
  if {![file isfile $route_log]} { return "" }
  # Older routers printed intermediate iterations in the same format.
  set count ""
  set completed 0
  set fh [open $route_log r]
  while {[gets $fh line] >= 0} {
    if {[regexp {^\[INFO DRT-0199\]\s+Number of violations = ([0-9]+)\.} $line _ n]
        || [regexp {^INFO\(OR\): detailed route DRC count=([0-9]+)$} $line _ n]} {
      set count $n
      set completed 0
    } elseif {[regexp {^write_sdc\s+(\S*/)?5_route\.sdc\s*$} $line]} {
      set completed 1
    }
  }
  close $fh
  if {$completed} { return $count }
  return ""
}

proc _parse_finish_erc_counts {finish_rpt} {
  set max_slew [_parse_first_match $finish_rpt {^max slew violation count ([0-9]+)$}]
  set max_cap [_parse_first_match $finish_rpt {^max cap violation count ([0-9]+)$}]
  set max_fanout [_parse_first_match $finish_rpt {^max fanout violation count ([0-9]+)$}]

  if {$max_slew eq "" || $max_cap eq "" || $max_fanout eq ""} {
    return [list "" "" "" ""]
  }

  set total [expr {int($max_slew) + int($max_cap) + int($max_fanout)}]
  return [list $max_slew $max_cap $max_fanout $total]
}

# Match the deck layer count to the complete technology stack before RCX.
proc pin3d_require_rcx_layer_match {rules} {
  set model [open $rules r]
  try {
    set header [read $model 4096]
  } finally {
    close $model
  }
  if {![regexp {LayerCount\s+(\d+)} $header -> model_layers]} {
    error "Cannot determine LayerCount from $rules"
  }
  set routing_layers 0
  foreach layer [[ord::get_db_tech] getLayers] {
    if {[$layer getRoutingLevel] > 0} { incr routing_layers }
  }
  if {$model_layers != $routing_layers} {
    error "RCX layer mismatch: rules=$model_layers technology=$routing_layers"
  }
  puts "INFO(RC): verified RCX rules=$rules routing_layers=$routing_layers"
}

proc _configure_openroad_power_activity_for_eval {} {
  if {[llength [info commands set_power_activity]] == 0} {
    return
  }

  # Match the default final-eval intent to a Cadence-like vectorless setup by
  # seeding primary inputs and sequential outputs together.
  set input_activity 0.2
  set duty 0.5
  set ff_output_activity 0.2

  set clocks [all_clocks]
  if {[llength $clocks] == 0} {
    puts "WARN(OR): skip power activity setup because no clocks are defined"
    return
  }

  catch {unset_power_activity -input}
  catch {unset_power_activity -global}

  puts "INFO(OR): set_power_activity -input -activity $input_activity -duty $duty"
  set_power_activity -input -activity $input_activity -duty $duty

  set ff_q_pins [all_registers -output_pins]
  if {[llength $ff_q_pins] == 0} {
    puts "WARN(OR): skip FF output activity setup because no register output pins were found"
  } else {
    catch {unset_power_activity -pins $ff_q_pins}
    puts "INFO(OR): set_power_activity -pins <[llength $ff_q_pins] register outputs> -activity $ff_output_activity -duty $duty"
    set_power_activity -pins $ff_q_pins -activity $ff_output_activity -duty $duty
  }
}

proc _write_openroad_final_summary {summary_path finish_rpt wire_rpt cross_tier_stats drc_rpt} {
  set time_unit [_parse_first_match $finish_rpt {^Time Unit (\S+)}]
  set wns [_parse_first_match $finish_rpt {^wns max (\S+)}]
  set tns [_parse_first_match $finish_rpt {^tns max (\S+)}]
  set setup_slack [_parse_first_match $finish_rpt {^worst slack max (\S+)}]
  set hold_wns [_parse_first_match $finish_rpt {^wns min (\S+)}]
  set hold_tns [_parse_first_match $finish_rpt {^tns min (\S+)}]
  set hold_slack [_parse_first_match $finish_rpt {^worst slack min (\S+)}]
  set unconstrained [_parse_first_match $finish_rpt {^unconstrained endpoint count ([0-9]+)$}]
  set unclocked [_parse_first_match $finish_rpt {^unclocked register/latch pin count ([0-9]+)$}]
  set total_power [_parse_total_power_from_finish_report $finish_rpt]
  set wire_length [_parse_wire_length_from_report $wire_rpt]
  lassign [_collect_openroad_area_metrics] core_area std_cell_area macro_area
  set hb_via_count [_count_hb_vias_from_openroad_db]
  set drc_violations [_count_route_drc_violations $drc_rpt]
  set fep_violations [_parse_first_match $finish_rpt {^setup violation count ([0-9]+)$}]
  set hold_violations [_parse_first_match $finish_rpt {^hold violation count ([0-9]+)$}]
  lassign [_parse_finish_erc_counts $finish_rpt] erc_max_slew erc_max_cap erc_max_fanout erc_total

  set fh [open $summary_path w]
  puts $fh "=== OpenROAD Pin3DFlow – Final Metrics ==="
  puts $fh "Out dir     : $::env(LOG_DIR)"
  puts $fh ""
  puts $fh [format "%-26s %s" "Core Area" [_metric_or_na $core_area]]
  puts $fh [format "%-26s %s" "StdCell Area" [_metric_or_na $std_cell_area]]
  puts $fh [format "%-26s %s" "Macro Area" [_metric_or_na $macro_area]]
  puts $fh [format "%-26s %s" "Total Power" [_metric_or_na $total_power]]
  puts $fh [format "%-26s %s" "Wire Length" [_metric_or_na $wire_length]]
  puts $fh [format "%-26s %s" "Time Unit" [_metric_or_na $time_unit]]
  puts $fh [format "%-26s %s" "WNS" [_metric_or_na $wns]]
  puts $fh [format "%-26s %s" "TNS" [_metric_or_na $tns]]
  puts $fh [format "%-26s %s" "Setup Worst Slack" [_metric_or_na $setup_slack]]
  puts $fh [format "%-26s %s" "Hold WNS" [_metric_or_na $hold_wns]]
  puts $fh [format "%-26s %s" "Hold TNS" [_metric_or_na $hold_tns]]
  puts $fh [format "%-26s %s" "Hold Worst Slack" [_metric_or_na $hold_slack]]
  puts $fh [format "%-26s %s" "Hold Violations" [_metric_or_na $hold_violations]]
  puts $fh [format "%-26s %s" "Unconstrained Endpoints" [_metric_or_na $unconstrained]]
  puts $fh [format "%-26s %s" "Unclocked Register Pins" [_metric_or_na $unclocked]]
  puts $fh [format "%-26s %s" "DRC Violations" [_metric_or_na $drc_violations]]
  puts $fh [format "%-26s %s" "FEP Violations" [_metric_or_na $fep_violations]]
  puts $fh [format "%-26s %s" "HB VIA Count (Phys)" [_metric_or_na $hb_via_count]]
  if {[dict size $cross_tier_stats] > 0} {
    puts $fh [format "%-26s %s" "Cross-Tier Nets" [dict get $cross_tier_stats cross_tier_all]]
    puts $fh [format "%-26s %s" "Same-Tier IO Nets" [dict get $cross_tier_stats same_tier_io_nets]]
    puts $fh ""
    puts $fh "=== Cross-Tier Breakdown ==="
    puts $fh [format "%-26s %s" "Upper_Bottom" [dict get $cross_tier_stats upper_bottom]]
    puts $fh [format "%-26s %s" "Upper_IO" [dict get $cross_tier_stats upper_io]]
    puts $fh [format "%-26s %s" "Bottom_IO" [dict get $cross_tier_stats bottom_io]]
    puts $fh [format "%-26s %s" "Upper_Bottom_IO" [dict get $cross_tier_stats upper_bottom_io]]
    puts $fh [format "%-26s %s" "Unknown_Tier" [dict get $cross_tier_stats unknown]]
  }
  puts $fh ""
  puts $fh "=== ERC (Electrical: report_check_types) ==="
  puts $fh [format "%-26s %s" "Max Slew Violations" [_metric_or_na $erc_max_slew]]
  puts $fh [format "%-26s %s" "Max Cap Violations" [_metric_or_na $erc_max_cap]]
  puts $fh [format "%-26s %s" "Max Fanout Violations" [_metric_or_na $erc_max_fanout]]
  puts $fh [format "%-26s %s" "ERC Total (sum)" [_metric_or_na $erc_total]]
  close $fh
}
