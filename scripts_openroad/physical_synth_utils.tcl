# Helpers specific to the OpenROAD 2D physical synthesis process.

# OpenSTA overwrites a cell limit on a second set_max_fanout. Observe the
# resolved design value during read_sdc, including Tcl expressions and
# sourced constraints. Port limits go through a separate setter.
proc tech_opt_capture_fanout {cmd code result op} {
  lassign $cmd setter cell minmax value
  if {!$code && $minmax eq "max" && [get_name $cell] eq [current_design]} {
    set ::tech_opt_sdc_fanout $value
  }
}

proc tech_opt_load_design {def sdc limit} {
  if {![regexp {^(0|[1-9][0-9]*)$} $limit] || ![string is integer -strict $limit]} {
    error "MAX_FANOUT_2D must be a non-negative integer, got '$limit'"
  }
  if {$limit == 0} {
    load_design $def $sdc "2D physical synthesis"
    puts "TECH_OPT_MAX_FANOUT requested=0 effective=SDC"
    return
  }
  set setter ::sta::set_cell_fanout_limit
  if {![llength [info commands $setter]]} {
    error "Cannot inspect the SDC fanout limit on this OpenSTA build. Use MAX_FANOUT_2D=0 to keep the SDC."
  }
  set ::tech_opt_sdc_fanout ""
  trace add execution $setter leave tech_opt_capture_fanout
  set code [catch {load_design $def $sdc "2D physical synthesis"} message options]
  trace remove execution $setter leave tech_opt_capture_fanout
  set effective $::tech_opt_sdc_fanout
  unset ::tech_opt_sdc_fanout
  if {$code} { return -options $options $message }
  if {$effective eq "" || $limit < $effective} {
    set_max_fanout $limit [current_design]
    set effective $limit
  }
  puts "TECH_OPT_MAX_FANOUT requested=$limit effective=$effective"
}

proc tech_opt_post_dp_repair {skip_design skip_timing} {
  if {$skip_design && $skip_timing} { return }
  # Improvement changes pin locations. Electrical repair can then change
  # topology again, so refresh placement RC before each enabled pass.
  if {!$skip_design} {
    log_cmd estimate_parasitics -placement
    puts "TECH_OPT_STAGE incremental_design_repair"
    repair_design_helper
  }
  if {!$skip_timing} {
    log_cmd estimate_parasitics -placement
    puts "TECH_OPT_STAGE incremental_timing_repair"
    repair_timing_helper
  }
}

proc tech_opt_require_file {path label} {
  if {![file isfile $path] || [file size $path] == 0} {
    error "TECH_OPT: missing or empty $label: $path"
  }
}

proc tech_opt_write_fanout_report {path label} {
  set block [ord::get_db_block]
  if {$block eq "NULL"} {
    error "TECH_OPT: no linked design while writing fanout report"
  }

  set records {}
  foreach net [odb::dbBlock_getNets $block] {
    set signal_type [odb::dbNet_getSigType $net]
    if {$signal_type in {POWER GROUND}} {
      continue
    }
    set terminal_count [llength [odb::dbNet_getITerms $net]]
    if {![catch {set bterms [odb::dbNet_getBTerms $net]}]} {
      incr terminal_count [llength $bterms]
    }
    set fanout [expr {max(0, $terminal_count - 1)}]
    lappend records [list $fanout [odb::dbNet_getName $net]]
  }
  set records [lsort -integer -decreasing -index 0 $records]

  set fh [open $path w]
  puts $fh "label=$label"
  puts $fh "net_count=[llength $records]"
  if {[llength $records] > 0} {
    puts $fh "max_fanout=[lindex [lindex $records 0] 0]"
  } else {
    puts $fh "max_fanout=0"
  }
  foreach threshold {16 32 64 128 256 512 1024} {
    set count 0
    foreach record $records {
      if {[lindex $record 0] < $threshold} {
        break
      }
      incr count
    }
    puts $fh "fanout_ge_${threshold}=$count"
  }
  puts $fh ""
  puts $fh "top_fanout_nets"
  set rank 0
  foreach record [lrange $records 0 99] {
    incr rank
    puts $fh [format "%4d %8d %s" $rank [lindex $record 0] [lindex $record 1]]
  }
  close $fh
}

proc tech_opt_append_area_report {path label} {
  set block [ord::get_db_block]
  if {$block eq "NULL"} {
    error "TECH_OPT: no linked design while writing area report"
  }
  sta::redirect_string_begin
  set capture_code [catch {report_design_area} area_result area_options]
  set area_text [sta::redirect_string_end]
  if {$capture_code} {
    return -options $area_options $area_result
  }

  set fh [open $path a]
  puts $fh ""
  puts $fh "=========================================================================="
  puts $fh "$label report_design_area"
  puts $fh "--------------------------------------------------------------------------"
  puts $fh "instance_count=[llength [odb::dbBlock_getInsts $block]]"
  puts -nonewline $fh $area_text
  close $fh
}

proc tech_opt_save_stage {directory stage_name} {
  set base [file join $directory $stage_name]
  log_cmd write_db "${base}.odb"
  log_cmd write_def "${base}.def"
  log_cmd write_verilog "${base}.v"
  log_cmd write_sdc -no_timestamp "${base}.sdc"
}

proc tech_opt_check_partition_content {path label} {
  set block [ord::get_db_block]
  set fh [open $path w]
  puts $fh "label=$label"
  set physical_cells 0
  set special_wires 0
  set routed_nets 0
  foreach inst [$block getInsts] {
    set master [$inst getMaster]
    set kind [$master getType]
    if {[$master isFiller] || [$master isEndCap] ||
        $kind in {CORE_WELLTAP CORE_SPACER}} {
      incr physical_cells
      puts $fh "physical_cell=[$inst getName] master=[$master getName] type=$kind"
    }
  }
  foreach net [$block getNets] {
    incr special_wires [llength [$net getSWires]]
    if {[$net getWire] ne "NULL"} { incr routed_nets }
  }
  puts $fh "physical_only_cells=$physical_cells"
  puts $fh "special_wires=$special_wires"
  puts $fh "routed_nets=$routed_nets"
  close $fh
  if {$physical_cells || $special_wires || $routed_nets} {
    error "TECH_OPT: $label contains physical-only cells or routing; rerun ord-floorplan and ord-io in a clean results directory. See $path"
  }
  puts "TECH_OPT_CONTENT_CHECK label=$label physical_only_cells=0 special_wires=0 routed_nets=0"
}
