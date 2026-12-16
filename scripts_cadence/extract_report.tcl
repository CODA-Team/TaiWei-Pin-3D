# ============================================================
# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# extract_report.tcl — Unified reporting (Cadence Innovus)
#   extract_report -postRoute -outdir <DIR> \
#                   [-write_csv <csvpath>] [-write_summary <txtpath>]
#
# Metrics:
#   timing/power/area/wl/cong + drc/fep + hb_via_count + cross_tier_nets
#   connectivity (verifyConnectivity): IMPVFC-92/94/200/total
#   ERC (electrical) via report_constraint: max_tran/max_cap/max_fanout
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/tier_metrics.tcl

proc _open_any {path} {
  if {![file exists $path]} { return "" }
  set fp [open $path r]
  if {[string match *.gz $path]} { zlib push gunzip $fp }
  return $fp
}

proc _ensure_dir {d} { if {![file exists $d]} { file mkdir $d } }

# --------------------------
# Timing / Power / Area / WL
# --------------------------
proc extract_from_timing_rpt {timing_rpt} {
  set wns ""; set tns ""; set hc ""; set vc ""; set flag 0
  set fp [_open_any $timing_rpt]
  if {$fp eq ""} {
    set fp [_open_any [file rootname $timing_rpt]]
    if {$fp eq ""} { error "Missing timeDesign report $timing_rpt" }
  }
  while {[gets $fp line] >= 0} {
    if {$flag == 0} { set words [split $line "|"] } else { set words [split $line] }
    if {[llength $words] < 2} { continue }
    if {[string map {" " ""} [lindex $words 1]] eq "WNS(ns):"} {
      set wns [string map {" " ""} [lindex $words 2]]
    } elseif {[string map {" " ""} [lindex $words 1]] eq "TNS(ns):"} {
      set tns [string map {" " ""} [lindex $words 2]]
      set flag 1
    } elseif {[llength $words] == 7 && [lindex $words 0] eq "Routing"} {
      set hc [lindex $words 2]; set vc [lindex $words 5]; break
    }
  }
  close $fp
  # An unconstrained or incomplete report cannot establish zero slack.
  if {$wns eq "" || $tns eq ""} {
    puts stderr "WARN(CDS): Missing WNS or TNS in $timing_rpt"
    if {$wns eq ""} { set wns N/A }
    if {$tns eq ""} { set tns N/A }
  }
  return [list $wns $tns $hc $vc]
}

proc extract_from_power_rpt {power_rpt} {
  if {![file exists $power_rpt]} { return "" }
  set power ""
  set fp [open $power_rpt r]
  while {[gets $fp line] >= 0} {
    if {[llength $line] == 3 && [lindex $line 0] eq "Total"} {
      set power [lindex $line 2]; break
    }
  }
  close $fp
  return $power
}

proc extract_cell_area {} {
  set macro_area 0
  set std_cell_area 0
  catch {
    set macro_area [expr [join [dbget [dbget top.insts.cell.subClass block -p2 ].area ] +]]
  }
  catch {
    set std_cell_area [expr [join [dbget [dbget top.insts.cell.subClass block -v -p2 ].area ] +]]
  }
  if {$macro_area eq ""} { set macro_area 0 }
  if {$std_cell_area eq ""} { set std_cell_area 0 }
  return [list $macro_area $std_cell_area]
}

proc extract_wire_length {} {
  if {[catch {set val [expr [join [dbget top.nets.wires.length] +]]}] || $val eq ""} {
    return N/A
  }
  return $val
}

# --------------------------
# FEP
# --------------------------
proc extract_fep {report_file_path} {
  set paths [report_timing -check_type setup -begin_end_pair -collection]
  set ep2min [dict create]
  foreach_in_collection p $paths {
    set slack [get_property $p slack]
    if {$slack < 0} {
      set ep [get_object_name [get_property $p capturing_point]]
      if {![dict exists $ep2min $ep]} {
        dict set ep2min $ep $slack
      } else {
        set cur [dict get $ep2min $ep]
        if {$slack < $cur} { dict set ep2min $ep $slack }
      }
    }
  }
  set FEP_vios [dict size $ep2min]
  set FEP_TNS 0.0
  set FEP_WNS 0.0
  if {$FEP_vios > 0} {
    set FEP_WNS 1e9
    dict for {ep s} $ep2min {
      set FEP_TNS [expr {$FEP_TNS + $s}]
      set FEP_WNS [expr {min($FEP_WNS, $s)}]
    }
  }
  set fid [open $report_file_path w]
  puts $fid "Total FEP Violations: $FEP_vios"
  puts $fid "Total FEP TNS: $FEP_TNS"
  puts $fid "Total FEP WNS: $FEP_WNS"
  close $fid
  return $FEP_vios
}

# --------------------------
# DRC
# --------------------------
# Reject incomplete reports instead of reporting a successful zero count.
proc cds_drc_count {path} {
  set fp [open $path r]
  try {
    while {[gets $fp line] >= 0} {
      if {[regexp {Total Violations\s*:\s*(\d+)} $line -> count]} { return $count }
      if {[string match "*No DRC violations were found*" $line]} { return 0 }
    }
  } finally {
    close $fp
  }
  error "Missing DRC summary in $path"
}

proc extract_drc {drc_rpt} {
  cds_verify_drc -exclude_pg_net -limit 0 -report $drc_rpt
  return [cds_drc_count $drc_rpt]
}

# --------------------------
# HB via count (Physical Total)
# --------------------------
proc count_hb_viaInst {cutlayer} {
  if {![llength [dbGet -e head.layers.name $cutlayer]]} {
    error "HB cut layer '$cutlayer' not found"
  }
  # Count via instance pointers on regular and special wires, once each.
  set regular [dbGet -e -u -p3 top.nets.vias.via.cutLayer.name $cutlayer]
  set special [dbGet -e -u -p3 top.nets.sVias.via.cutLayer.name $cutlayer]
  return [llength [lsort -unique [concat $regular $special]]]
}

# ============================================================
# Helpers
# ============================================================
proc _write_failed_report {rpt err} {
  set fh [open $rpt w]
  puts $fh "REPORT_FAILED: $err"
  close $fh
}

proc _capture_cmd_to_file {rpt script_body} {
  if {![catch {
    if {[llength [info commands redirect]] > 0} {
      redirect -file $rpt $script_body
    } else {
      set txt [uplevel 1 $script_body]
      set fh [open $rpt w]
      puts $fh $txt
      close $fh
    }
  } err]} {
    return 1
  }
  _write_failed_report $rpt $err
  return 0
}

# ============================================================
# Connectivity & ERC
# ============================================================
# Read the complete summary. Special-net opens have a separate code from
# signal disconnections. A missing or interrupted report has no valid count.
proc _parse_verifyConnectivity {rpt} {
  set fp [open $rpt r]
  set state header
  set total ""
  set counts [dict create 92 0 94 0 200 0]
  try {
    while {[gets $fp line] >= 0} {
      set line [string trim $line]
      if {$line eq "Begin Summary"} { set state summary; continue }
      if {$state ne "summary"} { continue }
      if {$line eq "End Summary"} { set state complete; break }
      if {$line eq "Found no problems or warnings."} {
        set total 0
      } elseif {[regexp {^([0-9]+)\s+Problem\(s\)\s+\(IMPVFC-(\d+)\):} $line -> count id]} {
        dict incr counts $id $count
      } elseif {[regexp {^(\d+)\s+total\s+info\(s\)\s+created\.} $line -> count]} {
        set total $count
      }
    }
  } finally {
    close $fp
  }
  if {$state ne "complete" || $total eq ""} {
    error "Missing or incomplete connectivity summary in $rpt"
  }
  return [list [dict get $counts 92] [dict get $counts 94] $total [dict get $counts 200]]
}

proc run_erc_report_check_types {rpt} {
  set body { report_constraint -all_violators -max_transition -max_capacitance -max_fanout }
  return [_capture_cmd_to_file $rpt $body]
}

proc _parse_erc_check_types {rpt} {
  # _capture_cmd_to_file can leave only a REPORT_FAILED line. A clean
  # check requires an explicit result for each requested constraint.
  set missing [list N/A N/A N/A N/A]
  if {![file isfile $rpt]} { return $missing }
  set counts [dict create]
  set fp [open $rpt r]
  set mode "none"
  while {[gets $fp line] >= 0} {
    set l [string trim $line]
    if {$l eq ""} { continue }
    if {[regexp -nocase {Check\s*type\s*:\s*max_transition} $l]} { set mode "slew"; continue }
    if {[regexp -nocase {Check\s*type\s*:\s*max_capacitance} $l]} { set mode "cap"; continue }
    if {[regexp -nocase {Check\s*type\s*:\s*max_fanout} $l]} { set mode "fanout"; continue }
    if {$mode eq "none"} { continue }
    if {[string match "*No Violations found*" $l]} {
      dict set counts $mode 0
      set mode none
      continue
    }
    if {[string match "-*" $l] || [string match "+*" $l]} { continue }
    if {[string first "Pin Name" $l] != -1} { continue }
    dict incr counts $mode
  }
  close $fp
  if {[dict size $counts] != 3} { return $missing }
  set ms [dict get $counts slew]
  set mc [dict get $counts cap]
  set mf [dict get $counts fanout]
  set total [expr {$ms + $mc + $mf}]
  return [list $ms $mc $mf $total]
}

# ============================================================
# Main Extraction Logic
# ============================================================
proc _extract_postRoute {outdir} {
  set stage "Final"
  _ensure_dir $outdir

  set tr_out [file join $outdir timingReports]
  _ensure_dir $tr_out

  # 1) Timing
  cds::log_cmd timeDesign -postRoute -prefix ${stage} -outDir $tr_out

  # 2) Include the net from each primary input to its first loads. This keeps
  # direct and buffered clock roots comparable. Innovus includes it in Total.
  set power_rpt [file join $outdir power_${stage}.rpt]
  cds::log_cmd set_power_analysis_mode -enable_input_net_power true
  report_power > $power_rpt

  # 3) Parse timing summary
  set tpath_gz [file join $tr_out ${stage}.summary.gz]
  set tpath    [file join $tr_out ${stage}.summary]
  set timing_path [expr {[file exists $tpath_gz] ? $tpath_gz : $tpath}]
  set rpt1  [extract_from_timing_rpt $timing_path]
  set rpt2  [extract_from_power_rpt  $power_rpt]
  set rpt3  [extract_cell_area]
  set rpt4  [extract_wire_length]

  # 4) DRC & FEP
  # Preserve the signal-only metric. Check all nets separately so shorts
  # involving a supply rail remain visible in the final evaluation.
  set drc_v [extract_drc [file join $outdir drc.rpt]]
  set all_rpt [file join $outdir drc_all.rpt]
  cds_verify_drc -limit 0 -report $all_rpt
  set drc_all [cds_drc_count $all_rpt]
  set fep_v [extract_fep [file join $outdir fep.rpt]]

  # 5) Count physical via instances independently of logical crossings.
  set hb_via_cnt [count_hb_viaInst [::tier_metrics::hb_layer]]

  # Generate report inside outdir
  set cross_tier_rpt [file join $outdir "cross_tier_nets.list"]
  set mode [_pin3d_metric_report_mode]
  if {$mode eq "off"} { set mode summary }
  set cross_tier_stats [extract_cross_tier_net_stats $cross_tier_rpt -mode $mode]
  set cross_tier_cnt [dict get $cross_tier_stats cross_tier_all]
  set cross_tier_upper_bottom [dict get $cross_tier_stats upper_bottom]
  set cross_tier_upper_io [dict get $cross_tier_stats upper_io]
  set cross_tier_bottom_io [dict get $cross_tier_stats bottom_io]
  set cross_tier_upper_bottom_io [dict get $cross_tier_stats upper_bottom_io]
  set cross_tier_unknown [dict get $cross_tier_stats unknown]

  # 6) Connectivity
  set conn_rpt [file join $outdir erc_connectivity.rpt]
  cds::log_cmd verify_connectivity -error 0 -geom_connect -no_antenna -report $conn_rpt
  lassign [_parse_verifyConnectivity $conn_rpt] conn92 conn94 conn_total conn200

  # 7) ERC
  set erc_rpt [file join $outdir erc_check_types.rpt]
  run_erc_report_check_types $erc_rpt
  lassign [_parse_erc_check_types $erc_rpt] erc_ms erc_mc erc_mf erc_total

  # 8) Assemble
  set core_area 0
  catch { set core_area [dbget top.fplan.coreBox_area] }

  set std_area  [lindex $rpt3 1]
  set mac_area  [lindex $rpt3 0]
  lassign $rpt1 wns tns hc vc

  return "$stage,$core_area,$std_area,$mac_area,$rpt2,$rpt4,$wns,$tns,$hc,$vc,$drc_v,$fep_v,$hb_via_cnt,$cross_tier_cnt,$cross_tier_upper_bottom,$cross_tier_upper_io,$cross_tier_bottom_io,$cross_tier_upper_bottom_io,$cross_tier_unknown,$conn92,$conn94,$conn_total,$erc_ms,$erc_mc,$erc_mf,$erc_total,$conn200,$drc_all"
}

# ---- Public entrypoint ----
proc extract_report {args} {
  set mode ""; set outdir "."; set write_csv ""; set write_sum ""
  set i 0
  while {$i < [llength $args]} {
    set a [lindex $args $i]
    switch -- $a {
      -postRoute      { set mode "postRoute" }
      -outdir         { incr i; set outdir    [lindex $args $i] }
      -write_csv      { incr i; set write_csv [lindex $args $i] }
      -write_summary  { incr i; set write_sum [lindex $args $i] }
      default         { error "extract_report: unknown option '$a'" }
    }
    incr i
  }

  if {$mode eq ""} { error "extract_report: specify -postRoute" }

  set csv_line ""
  if {$mode eq "postRoute"} {
    set csv_line [_extract_postRoute $outdir]
  }

  if {$write_csv ne ""} {
    set fid [open $write_csv w]
    puts $fid "stage,core_area,std_cell_area,macro_area,total_power,wire_length,wns,tns,h_cong,v_cong,drc_violations,fep_violations,hb_via_count,cross_tier_nets,cross_tier_upper_bottom,cross_tier_upper_io,cross_tier_bottom_io,cross_tier_upper_bottom_io,cross_tier_unknown,connectivity_improvfc92,connectivity_improvfc94,connectivity_total,erc_max_slew,erc_max_cap,erc_max_fanout,erc_total_elec,connectivity_impvfc200,drc_violations_all_nets"
    puts $fid $csv_line
    close $fid
  }

  if {$write_sum ne ""} {
    set fh [open $write_sum w]
    puts $fh "=== Cadence Pin3DFlow – Final Metrics (postRoute) ==="
    puts $fh "Out dir     : $outdir"
    if {$write_csv ne ""} { puts $fh "CSV         : $write_csv" }
    puts $fh ""
    set f [split $csv_line ","]

    puts $fh [format "%-26s %s" "Core Area"              [lindex $f 1]]
    puts $fh [format "%-26s %s" "StdCell Area"           [lindex $f 2]]
    puts $fh [format "%-26s %s" "Macro Area"             [lindex $f 3]]
    puts $fh [format "%-26s %s" "Total Power"            [lindex $f 4]]
    puts $fh [format "%-26s %s" "Wire Length"            [lindex $f 5]]
    puts $fh [format "%-26s %s" "WNS (ns)"               [lindex $f 6]]
    puts $fh [format "%-26s %s" "TNS (ns)"               [lindex $f 7]]
    puts $fh [format "%-26s %s" "H Congestion"           [lindex $f 8]]
    puts $fh [format "%-26s %s" "V Congestion"           [lindex $f 9]]
    puts $fh [format "%-26s %s" "DRC Violations"         [lindex $f 10]]
    puts $fh [format "%-26s %s" "DRC All Nets"           [lindex $f 27]]
    puts $fh [format "%-26s %s" "FEP Violations"         [lindex $f 11]]
    puts $fh [format "%-26s %s" "HB VIA Count (Phys)"         [lindex $f 12]]
    puts $fh [format "%-26s %s" "Cross-Tier Nets"       [lindex $f 13]]
    puts $fh [format "%-26s %s" "Same-Tier IO Nets"     [expr {[lindex $f 15] + [lindex $f 16]}]]
    puts $fh ""
    puts $fh "=== Cross-Tier Breakdown ==="
    puts $fh [format "%-26s %s" "Upper_Bottom"           [lindex $f 14]]
    puts $fh [format "%-26s %s" "Upper_IO"               [lindex $f 15]]
    puts $fh [format "%-26s %s" "Bottom_IO"              [lindex $f 16]]
    puts $fh [format "%-26s %s" "Upper_Bottom_IO"        [lindex $f 17]]
    puts $fh [format "%-26s %s" "Unknown_Tier"           [lindex $f 18]]
    puts $fh ""
    puts $fh "=== Connectivity (verifyConnectivity) ==="
    puts $fh [format "%-26s %s" "IMPVFC-92 (Disconnected)" [lindex $f 19]]
    puts $fh [format "%-26s %s" "IMPVFC-94 (Dangling)"     [lindex $f 20]]
    puts $fh [format "%-26s %s" "IMPVFC-200 (Special opens)" [lindex $f 26]]
    puts $fh [format "%-26s %s" "Total (info created)"     [lindex $f 21]]
    puts $fh ""
    puts $fh "=== ERC (Electrical: report_constraint) ==="
    puts $fh [format "%-26s %s" "Max Slew Violations"      [lindex $f 22]]
    puts $fh [format "%-26s %s" "Max Cap Violations"       [lindex $f 23]]
    puts $fh [format "%-26s %s" "Max Fanout Violations"    [lindex $f 24]]
    puts $fh [format "%-26s %s" "ERC Total (sum)"          [lindex $f 25]]
    close $fh
  }
  return $csv_line
}
# Shared tier classification
