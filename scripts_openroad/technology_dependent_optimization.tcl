# ============================================================
# technology_dependent_optimization.tcl  (ord-2d-opt)
# 2D physical synthesis for timing-aware tier partitioning.
# baseline: report the Yosys netlist in a separate OpenROAD process.
# optimize: start from the unmodified 2D IO DEF on every invocation.
# Input:  1_synth.sdc and either 1_synth.v or 2_2_floorplan_io.def.
# Output: 2_3_physical_synth.odb/.def/.v after check_placement.
# SKIP_2D_OPT_REPAIR=1 keeps the SDC and skips GPL resizing and repairs.
# DESIGN controls timing-driven GPL and post-DP electrical repair.
# TIMING controls both timing passes. TIE_FANOUT controls tie replication.
# ============================================================

source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/physical_synth_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_recovery.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl

# 1. Use a private directory for intermediate snapshots and reports.
set RESULTS_DIR [_get RESULTS_DIR]
set SDC_IN      [file join $RESULTS_DIR 1_synth.sdc]
set V_IN        [file join $RESULTS_DIR 1_synth.v]
set DEF_IN      [file join $RESULTS_DIR 2_2_floorplan_io.def]
set ODB_OUT     [file join $RESULTS_DIR 2_3_physical_synth.odb]
set DEF_OUT     [file join $RESULTS_DIR 2_3_physical_synth.def]
set V_OUT       [file join $RESULTS_DIR 2_3_physical_synth.v]
set stage_name  2_3_physical_synth
set stage_results [file join $RESULTS_DIR $stage_name]
set stage_reports [file join [_get REPORTS_DIR] $stage_name]
file mkdir $stage_results $stage_reports
set ::env(REPORTS_DIR) $stage_reports

tech_opt_require_file $SDC_IN "synthesis SDC"
set mode [_get TECH_OPT_MODE optimize]
if {$mode eq "baseline"} {
  tech_opt_require_file $V_IN "synthesis netlist"
  load_design $V_IN $SDC_IN "2D synthesis input"
  report_metrics 1 "synthesis input" true false
  tech_opt_append_area_report [file join $stage_reports 1_synthesis_input.rpt] "synthesis input"
  tech_opt_write_fanout_report [file join $stage_reports 1_synth_fanout.rpt] "1_synth.v"
  exit
}
if {$mode ne "optimize"} { error "TECH_OPT_MODE must be baseline or optimize" }
set skip_repair [stage_skip_repair SKIP_2D_OPT_REPAIR]
set skip_design [repair_step_skipped SKIP_2D_OPT_REPAIR_DESIGN $skip_repair]
set skip_timing [repair_step_skipped SKIP_2D_OPT_REPAIR_TIMING $skip_repair]
set skip_ties   [repair_step_skipped SKIP_2D_OPT_REPAIR_TIE_FANOUT $skip_repair]
set skip_post_dp [repair_step_skipped SKIP_2D_OPT_REPAIR_POST_DP $skip_repair]

# 2. Refine IO using the coarse placement, then place any macros.
# Keep tap, endcap, filler and PDN insertion out of the partition netlist.
tech_opt_require_file $DEF_IN "ord-io DEF"
set fanout_limit [_get MAX_FANOUT_2D 32]
if {$skip_repair} { set fanout_limit 0 }
tech_opt_load_design $DEF_IN $SDC_IN $fanout_limit
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl

tech_opt_check_partition_content [file join $stage_reports input_content.rpt] input

puts "TECH_OPT_STAGE io_placement"
source $::env(OPENROAD_SCRIPTS_DIR)/io_place.tcl

puts "TECH_OPT_STAGE macro_placement"
source $::env(OPENROAD_SCRIPTS_DIR)/place_macro_util.tcl
tech_opt_save_stage $stage_results post_macro_place

# 3. Timing-driven GPL invokes repair_design internally. Omit that mode
# when skipping repair, while retaining routability-driven placement.
puts "TECH_OPT_STAGE global_placement"
set place_density [calculate_placement_density]
log_cmd fastroute_setup
set global_placement_args {-routability_driven}
if {!$skip_design} {
  lappend global_placement_args -timing_driven -keep_resize_below_overflow 1
}
log_cmd global_placement \
    -density $place_density \
    -skip_initial_place \
    -pad_left $::env(CELL_PAD_IN_SITES_GLOBAL_PLACEMENT) \
    -pad_right $::env(CELL_PAD_IN_SITES_GLOBAL_PLACEMENT) \
    {*}$global_placement_args

log_cmd estimate_parasitics -placement
report_metrics 2 "before place opt" true false
tech_opt_append_area_report \
    [file join $stage_reports 2_before_place_opt.rpt] "before place opt"
tech_opt_write_fanout_report \
    [file join $stage_reports before_place_opt_fanout.rpt] "before place opt"
tech_opt_save_stage $stage_results post_global_place

# 4. Repair timing and replicate tie cells before detailed placement.
if {!$skip_timing} {
  puts "TECH_OPT_STAGE timing_repair"
  repair_timing_helper
}
if {!$skip_ties} {
  puts "TECH_OPT_STAGE tie_fanout_repair"
  set tie_separation 5
  foreach spec [list $::env(TIELO_CELL_AND_PORT) $::env(TIEHI_CELL_AND_PORT)] {
    lassign $spec cell port
    set lib_cell [lindex [get_lib_cell $cell] 0]
    set lib [get_name [get_property $lib_cell library]]
    log_cmd repair_tie_fanout -separation $tie_separation $lib/$cell/$port
  }
}

log_cmd estimate_parasitics -placement
report_metrics 3 "after place opt" true false
tech_opt_append_area_report \
    [file join $stage_reports 3_after_place_opt.rpt] "after place opt"
tech_opt_write_fanout_report \
    [file join $stage_reports after_place_opt_fanout.rpt] "after place opt"
tech_opt_check_partition_content [file join $stage_reports before_dp_content.rpt] before_dp
tech_opt_save_stage $stage_results post_place_opt

# 5. Legalize and check the optimized placement.
puts "TECH_OPT_STAGE detailed_placement"
if {[find_macros] ne ""} {
  # Remove row segments covered by macros without inserting physical-only cells.
  log_cmd cut_rows -halo_width_x 0 -halo_width_y 0
}
log_cmd set_placement_padding -global \
    -left $::env(CELL_PAD_IN_SITES_DETAIL_PLACEMENT) \
    -right $::env(CELL_PAD_IN_SITES_DETAIL_PLACEMENT)
# Improvement requires a legal input. A bounded DPL retry restores the
# original positions and must pass check_placement before reaching DPO.
pin3d_legalize_2d 2d_opt
puts "TECH_OPT_STAGE improve_placement"
log_cmd improve_placement
log_cmd optimize_mirroring
if {!$skip_post_dp} {
  tech_opt_post_dp_repair $skip_design $skip_timing
}
puts "TECH_OPT_STAGE final_detailed_placement"
log_cmd detailed_placement
log_cmd check_placement -verbose
puts "TECH_OPT_DP_CHECK_PASSED"

log_cmd estimate_parasitics -placement
report_metrics 4 "after detailed place" true false
tech_opt_append_area_report \
    [file join $stage_reports 4_after_detailed_place.rpt] "after detailed place"
tech_opt_write_fanout_report \
    [file join $stage_reports after_detailed_place_fanout.rpt] "after detailed place"
tech_opt_check_partition_content [file join $stage_reports output_content.rpt] output

# 6. Partition reads the ODB. View generation uses the matching DEF or
# Verilog. Both continue to read the original Tcl constraints in 1_synth.sdc.
log_cmd write_db $ODB_OUT
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
exit
