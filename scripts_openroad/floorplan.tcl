# ============================================================
# floorplan.tcl (ord-floorplan)
# Input:  1_synth.v and 1_synth.sdc.
# Output: 2_1_floorplan.odb/.def/.sdc. ord-io keeps the original Tcl SDC.
# SKIP_FLOORPLAN_REPAIR=1 skips both repair passes around timing restructure.
# The DESIGN and TIMING switches below apply to both sides of restructure.
# ============================================================
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl

# 1. Read synthesis and check constraints before changing the design.
set RESULTS_DIR [_get RESULTS_DIR]
set V_IN        [file join $RESULTS_DIR 1_synth.v]
set SDC_IN      [file join $RESULTS_DIR 1_synth.sdc]
set ODB_OUT     [file join $RESULTS_DIR 2_1_floorplan.odb]
set DEF_OUT     [file join $RESULTS_DIR 2_1_floorplan.def]
set SDC_OUT     [file join $RESULTS_DIR 2_1_floorplan.sdc]
set skip_repair [stage_skip_repair SKIP_FLOORPLAN_REPAIR]
set skip_design [repair_step_skipped SKIP_FLOORPLAN_REPAIR_DESIGN $skip_repair]
set skip_timing [repair_step_skipped SKIP_FLOORPLAN_REPAIR_TIMING $skip_repair]
utl::set_metrics_stage "floorplan__{}"
load_design $V_IN $SDC_IN "2D floorplan"
log_cmd check_setup
puts "Number of instances in netlist: [llength [get_cells -hier *]]"

# 2. Prefer an existing outline, then utilization, then explicit die/core.
if {[env_var_exists_and_non_empty FLOORPLAN_DEF]} {
  log_cmd read_def -floorplan_initialize $::env(FLOORPLAN_DEF)
} elseif {[env_var_exists_and_non_empty CORE_UTILIZATION]} {
  lassign [pin3d_core_margins 1.0] left bottom right top
  log_cmd initialize_floorplan -utilization $::env(CORE_UTILIZATION) \
    -aspect_ratio [_get CORE_ASPECT_RATIO 1.0] \
    -core_space [list $bottom $top $left $right] -site $::env(PLACE_SITE)
} else {
  log_cmd initialize_floorplan -die_area $::env(DIE_AREA) \
    -core_area $::env(CORE_AREA) -site $::env(PLACE_SITE)
}
if {[env_var_exists_and_non_empty MAKE_TRACKS]} {
  log_cmd source $::env(MAKE_TRACKS)
} elseif {[file isfile $::env(PLATFORM_DIR)/make_tracks.tcl]} {
  log_cmd source $::env(PLATFORM_DIR)/make_tracks.tcl
} else {
  log_cmd make_tracks
}

# 3. Remove ABC buffers and run the optional timing/area recovery passes.
log_cmd remove_buffers
if { [info exists ::env(RESYNTH_TIMING_RECOVER)] && $::env(RESYNTH_TIMING_RECOVER) == 1 } {
  if {!$skip_design} { log_cmd repair_design }
  if {!$skip_timing} { log_cmd repair_timing }
  # pre restructure area/timing report (ideal clocks)
  puts "Post synth-opt area"
  report_design_area
  report_worst_slack -min -digits 3
  puts "Post synth-opt wns"
  report_worst_slack -max -digits 3
  puts "Post synth-opt tns"
  report_tns -digits 3

  if {![info exists save_checkpoint] || $save_checkpoint} {
    log_cmd write_verilog $::env(RESULTS_DIR)/2_pre_abc_timing.v
  }

  log_cmd restructure -target timing -liberty_file $::env(DONT_USE_SC_LIB) \
              -work_dir $::env(RESULTS_DIR)

  if {![info exists save_checkpoint] || $save_checkpoint} {
    log_cmd write_verilog $::env(RESULTS_DIR)/2_post_abc_timing.v
  }

  # post restructure area/timing report (ideal clocks)
  log_cmd remove_buffers
  if {!$skip_design} { log_cmd repair_design }
  if {!$skip_timing} { log_cmd repair_timing }

  puts "Post restructure-opt wns"
  report_worst_slack -max -digits 3
  puts "Post restructure-opt tns"
  report_tns -digits 3

  # remove buffers inserted by optimization
  log_cmd remove_buffers
}

puts "Default units for flow"
report_units
report_units_metric

if { [info exists ::env(RESYNTH_AREA_RECOVER)] && $::env(RESYNTH_AREA_RECOVER) == 1 } {

  utl::push_metrics_stage "floorplan__{}__pre_restruct"
  set num_instances [llength [get_cells -hier *]]
  puts "number instances before restructure is $num_instances"
  puts "Design Area before restructure"
  report_design_area
  report_design_area_metrics
  utl::pop_metrics_stage

  if {![info exists save_checkpoint] || $save_checkpoint} {
    log_cmd write_verilog $::env(RESULTS_DIR)/2_pre_abc.v
  }

  set tielo_cell_name [lindex $env(TIELO_CELL_AND_PORT) 0]
  set tielo_lib_name [get_name [get_property [lindex [get_lib_cell $tielo_cell_name] 0] library]]
  set tielo_port $tielo_lib_name/$tielo_cell_name/[lindex $env(TIELO_CELL_AND_PORT) 1]

  set tiehi_cell_name [lindex $env(TIEHI_CELL_AND_PORT) 0]
  set tiehi_lib_name [get_name [get_property [lindex [get_lib_cell $tiehi_cell_name] 0] library]]
  set tiehi_port $tiehi_lib_name/$tiehi_cell_name/[lindex $env(TIEHI_CELL_AND_PORT) 1]

  log_cmd restructure -liberty_file $::env(DONT_USE_SC_LIB) -target "area" \
        -tiehi_port $tiehi_port \
        -tielo_port $tielo_port \
        -work_dir $::env(RESULTS_DIR)

  # remove buffers inserted by abc
  log_cmd remove_buffers

  if {![info exists save_checkpoint] || $save_checkpoint} {
    log_cmd write_verilog $::env(RESULTS_DIR)/2_post_abc.v
  }
  utl::push_metrics_stage "floorplan__{}__post_restruct"
  set num_instances [llength [get_cells -hier *]]
  puts "number instances after restructure is $num_instances"
  puts "Design Area after restructure"
  report_design_area
  report_design_area_metrics
  utl::pop_metrics_stage
}

# 4. Apply design-specific adjustments and publish the 2D checkpoint.
source_env_var_if_exists POST_FLOORPLAN_TCL
log_cmd write_def $DEF_OUT
log_cmd write_db $ODB_OUT
log_cmd write_sdc $SDC_OUT
exit
