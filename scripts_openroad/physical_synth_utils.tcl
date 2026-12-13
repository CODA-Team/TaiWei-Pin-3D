# 2D physical synthesis diagnostics and intermediate snapshots.
# Keep these helpers independent of the order of the optimization passes.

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
