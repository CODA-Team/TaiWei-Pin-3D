source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl

proc tech_opt_require_file {path label} {
  if {![file isfile $path] || [file size $path] == 0} {
    error "TECH_OPT: missing or empty $label: $path"
  }
}

proc tech_opt_require_env {name} {
  if {![info exists ::env($name)] || $::env($name) eq ""} {
    error "TECH_OPT: required environment variable is unset: $name"
  }
  return $::env($name)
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
  write_db "${base}.odb"
  write_def "${base}.def"
  write_verilog "${base}.v"
  write_sdc -no_timestamp "${base}.sdc"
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

proc tech_opt_publish_output {private_directory public_directory} {
  foreach extension {v def odb} {
    set source_path [file join $private_directory "post_detail_place.${extension}"]
    set temporary_path [file join $public_directory "2_2_floorplan_io.${extension}.tech_opt_tmp"]
    set public_path [file join $public_directory "2_2_floorplan_io.${extension}"]
    tech_opt_require_file $source_path "optimized ${extension} output"
    file copy -force $source_path $temporary_path
    file rename -force $temporary_path $public_path
  }
}

set mode "optimize"
if {[info exists ::env(TECH_OPT_MODE)] && $::env(TECH_OPT_MODE) ne ""} {
  set mode $::env(TECH_OPT_MODE)
}
if {$mode ni {baseline optimize}} {
  error "TECH_OPT: TECH_OPT_MODE must be baseline or optimize, got '$mode'"
}

set results_dir [tech_opt_require_env RESULTS_DIR]
set reports_root [tech_opt_require_env REPORTS_DIR]
set objects_root [tech_opt_require_env OBJECTS_DIR]
set logs_root [tech_opt_require_env LOG_DIR]
set stage_name "2_2_floorplan_io_opt"
set stage_results [file join $results_dir $stage_name]
set stage_reports [file join $reports_root $stage_name]
set stage_objects [file join $objects_root $stage_name]
set stage_logs [file join $logs_root $stage_name]
foreach directory [list $stage_results $stage_reports $stage_objects $stage_logs] {
  file mkdir $directory
}

# report_metrics writes through REPORTS_DIR.  Keep all optimization reports in
# this stage's private directory while preserving the flow's public paths.
set ::env(REPORTS_DIR) $stage_reports

set sdc_file [file join $results_dir 1_synth.sdc]
tech_opt_require_file $sdc_file "synthesis SDC"

if {$mode eq "baseline"} {
  set synth_netlist [file join $results_dir 1_synth.v]
  tech_opt_require_file $synth_netlist "synthesis netlist"
  load_design $synth_netlist $sdc_file "Technology-dependent optimization input metrics"
  source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
  report_metrics 1 "synthesis input" true false
  tech_opt_append_area_report \
      [file join $stage_reports 1_synthesis_input.rpt] "synthesis input"
  tech_opt_write_fanout_report \
      [file join $stage_reports 1_synth_fanout.rpt] "1_synth.v"
  puts "TECH_OPT_BASELINE_COMPLETE netlist=$synth_netlist"
  exit
}

set input_def [file join $results_dir 2_2_floorplan_io.def]
set input_odb [file join $results_dir 2_2_floorplan_io.odb]
set input_verilog [file join $results_dir 2_2_floorplan_io.v]
foreach item [list \
    [list $input_def "ord-io DEF"] \
    [list $input_odb "ord-io ODB"] \
    [list $input_verilog "ord-io Verilog"]] {
  tech_opt_require_file [lindex $item 0] [lindex $item 1]
}

file copy -force $input_def [file join $stage_results input.def]
file copy -force $input_odb [file join $stage_results input.odb]
file copy -force $input_verilog [file join $stage_results input.v]
file copy -force $sdc_file [file join $stage_results input.sdc]

# Match the 2D flow entry point by loading the DEF emitted by ord-io.
load_design $input_def $sdc_file "Technology-dependent optimization"
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl

tech_opt_check_partition_content [file join $stage_reports input_content.rpt] input

puts "TECH_OPT_STAGE io_placement"
source $::env(OPENROAD_SCRIPTS_DIR)/io_place.tcl

puts "TECH_OPT_STAGE macro_placement"
source $::env(OPENROAD_SCRIPTS_DIR)/place_macro_util.tcl
tech_opt_save_stage $stage_results post_macro_place

# 这里只优化供分区使用的逻辑网表，不插入 tap/endcap/filler 或 PDN。

puts "TECH_OPT_STAGE global_placement"
set place_density [calculate_placement_density]
fastroute_setup
set global_placement_args [list \
    -routability_driven \
    -timing_driven \
    -keep_resize_below_overflow 1]
log_cmd global_placement \
    -density $place_density \
    -skip_initial_place \
    -pad_left $::env(CELL_PAD_IN_SITES_GLOBAL_PLACEMENT) \
    -pad_right $::env(CELL_PAD_IN_SITES_GLOBAL_PLACEMENT) \
    {*}$global_placement_args

estimate_parasitics -placement
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
report_metrics 2 "before place opt" true false
tech_opt_append_area_report \
    [file join $stage_reports 2_before_place_opt.rpt] "before place opt"
tech_opt_write_fanout_report \
    [file join $stage_reports before_place_opt_fanout.rpt] "before place opt"
tech_opt_save_stage $stage_results post_global_place

# Run logical optimization before detailed placement, as in opt_lg_design.tcl.
puts "TECH_OPT_STAGE timing_repair"
pin3d_repair_timing_helper

puts "TECH_OPT_STAGE tie_fanout_repair"
set tie_separation 5
set tielo_cell_name [lindex $::env(TIELO_CELL_AND_PORT) 0]
set tielo_lib_name [get_name [get_property \
    [lindex [get_lib_cell $tielo_cell_name] 0] library]]
set tielo_pin "$tielo_lib_name/$tielo_cell_name/[lindex $::env(TIELO_CELL_AND_PORT) 1]"
repair_tie_fanout -separation $tie_separation $tielo_pin

set tiehi_cell_name [lindex $::env(TIEHI_CELL_AND_PORT) 0]
set tiehi_lib_name [get_name [get_property \
    [lindex [get_lib_cell $tiehi_cell_name] 0] library]]
set tiehi_pin "$tiehi_lib_name/$tiehi_cell_name/[lindex $::env(TIEHI_CELL_AND_PORT) 1]"
repair_tie_fanout -separation $tie_separation $tiehi_pin

estimate_parasitics -placement
report_metrics 3 "after place opt" true false
tech_opt_append_area_report \
    [file join $stage_reports 3_after_place_opt.rpt] "after place opt"
tech_opt_write_fanout_report \
    [file join $stage_reports after_place_opt_fanout.rpt] "after place opt"
tech_opt_check_partition_content [file join $stage_reports before_dp_content.rpt] before_dp
tech_opt_save_stage $stage_results post_place_opt

# Preserve the pre-DP snapshot above. Publish only the checked pre-CTS result.
puts "TECH_OPT_STAGE detailed_placement"
if {[find_macros] ne ""} {
  # Remove row segments covered by macros without inserting physical-only cells.
  log_cmd cut_rows -halo_width_x 0 -halo_width_y 0
}
set_placement_padding -global \
    -left $::env(CELL_PAD_IN_SITES_DETAIL_PLACEMENT) \
    -right $::env(CELL_PAD_IN_SITES_DETAIL_PLACEMENT)
# As in the 2D flow's legalization recovery, only DPL-0036 permits one
# improvement/retry pass. Every other error and the final placement must fail
# normally; never publish an illegal placement.
set initial_dpl_code [catch {log_cmd detailed_placement} initial_dpl_message initial_dpl_options]
if {$initial_dpl_code} {
  if {![string match "*DPL-0036*" $initial_dpl_message]} {
    return -options $initial_dpl_options $initial_dpl_message
  }
  puts "TECH_OPT_DP_RETRY initial_dpl_failed=$initial_dpl_message"
}
log_cmd improve_placement
log_cmd optimize_mirroring
log_cmd detailed_placement
check_placement -verbose
puts "TECH_OPT_DP_CHECK_PASSED"

estimate_parasitics -placement
report_metrics 4 "after detailed place" true false
tech_opt_append_area_report \
    [file join $stage_reports 4_after_detailed_place.rpt] "after detailed place"
tech_opt_write_fanout_report \
    [file join $stage_reports after_detailed_place_fanout.rpt] "after detailed place"
tech_opt_check_partition_content [file join $stage_reports output_content.rpt] output
tech_opt_save_stage $stage_results post_detail_place

# Publish the three ord-io artifacts only after every optimization step and
# report has completed successfully.  TritonPart consumes the updated ODB.
tech_opt_publish_output $stage_results $results_dir
set completion_file [file join $stage_results completed.env]
set completion_handle [open $completion_file w]
puts $completion_handle "status=complete"
puts $completion_handle "input=$input_def"
puts $completion_handle "output=[file join $results_dir 2_2_floorplan_io.odb]"
puts $completion_handle "detailed_placement=enabled"
puts $completion_handle "output_stage=post_detail_place"
puts $completion_handle "completed_at=[clock format [clock seconds] -format {%Y-%m-%d %H:%M:%S %z}]"
close $completion_handle

puts "TECH_OPT_STAGE_COMPLETE output=[file join $results_dir 2_2_floorplan_io.odb]"
