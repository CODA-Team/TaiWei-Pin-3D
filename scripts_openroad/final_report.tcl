# ============================================================
# final_report.tcl
# Finalize the routed design and report extracted timing and layout metrics.
# Inputs:  5_route.odb (preferred) or 5_route.def, plus 5_route.sdc.
# Outputs: 6_final.odb/.def/.v/.sdc, 6_final.spef with RCX, and openroad_final_summary.txt.
# RCX_ARGS appends extractor options. RCX_RULES selects the platform deck.
# ============================================================

# 1. Load utilities
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/final_util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/deleteRoutingObstructions.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl

# 2. Define stage files and options
set LOG_DIR           [_get LOG_DIR]
set RESULTS_DIR       [_get RESULTS_DIR]
set REPORTS_DIR       [_get REPORTS_DIR]
set stage_name        final
set ODB_IN            [file join $RESULTS_DIR 5_route.odb]
set DEF_IN            [file join $RESULTS_DIR 5_route.def]
set SDC_IN            [file join $RESULTS_DIR 5_route.sdc]
set ODB_OUT           [file join $RESULTS_DIR 6_final.odb]
set DEF_OUT           [file join $RESULTS_DIR 6_final.def]
set V_OUT             [file join $RESULTS_DIR 6_final.v]
set SDC_OUT           [file join $RESULTS_DIR 6_final.sdc]
set SPEF_OUT          [file join $RESULTS_DIR 6_final.spef]
set SUMMARY_OUT       [file join $LOG_DIR openroad_final_summary.txt]
set CROSS_TIER_REPORT [file join $LOG_DIR cross_tier_nets.list]
set CROSS_TIER_SUMMARY [file join $LOG_DIR cross_tier_nets.summary.rpt]
set WIRE_REPORT       [file join $REPORTS_DIR 6_wire_length.rpt]
set DRC_REPORT        [file join $REPORTS_DIR 5_route_drc.rpt]
set RCX_CONFIG_OUT    [file join $LOG_DIR openrcx_config.txt]
set FINISH_REPORT     [file join $REPORTS_DIR 6_finish.rpt]
set EVAL_JSON         [file join $REPORTS_DIR openroad_eval.json]

# A rerun may disable extraction or reporting. Remove only this stage's
# previous optional products before generating any new ones.
file delete -- $SPEF_OUT $RCX_CONFIG_OUT $FINISH_REPORT $EVAL_JSON
file delete -- [file join $REPORTS_DIR 6_def_drc_status.txt] [file join $REPORTS_DIR 6_def_drc.rpt]
set rcx_rules [_get RCX_RULES]
set rcx_args  [get_env_args RCX_ARGS]
set skip_metrics [env_var_equals SKIP_REPORT_METRICS 1]

# 3. Load the routed checkpoint and clean up the full-stack design.
# Prefer ODB, which retains pin access and the routing-layer range.
utl::set_metrics_stage "finish__{}"
set design_in $ODB_IN
if {![file isfile $design_in] || [file exists $design_in.stale]} {
  set design_in $DEF_IN
}
load_design $design_in $SDC_IN "Starting final report"
if {$design_in eq $DEF_IN} {
  pin3d_recheck_routed_def $REPORTS_DIR
}
set_propagated_clock [all_clocks]
log_cmd global_connect
log_cmd deleteRoutingObstructions

# 4. Check the configured RCX deck and publish the final design files.
if {$rcx_rules ne ""} {
  if {![file isfile $rcx_rules]} {
    error "RCX rules file is missing: $rcx_rules"
  }
  if {[_get PIN3D_REQUIRE_RCX_LAYER_MATCH 0]} {
    pin3d_require_rcx_layer_match $rcx_rules
  }
}
log_cmd write_db $ODB_OUT
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
log_cmd write_sdc $SDC_OUT

# 5. Extract routed parasitics into a separate SPEF and load it for STA.
if {$rcx_rules ne ""} {
  log_cmd define_process_corner -ext_model_index 0 X
  log_cmd extract_parasitics {*}$rcx_args -ext_model_file $rcx_rules
  log_cmd write_spef $SPEF_OUT
  file delete -- $::env(DESIGN_NAME).totCap
  log_cmd read_spef $SPEF_OUT
  set rc_source extracted_spef

  set rc_meta [open $RCX_CONFIG_OUT w]
  puts $rc_meta "rcx_rules=$rcx_rules"
  puts $rc_meta "technology_lef=[_get TECH_LEF]"
  puts $rc_meta "spef=$SPEF_OUT"
  puts $rc_meta "model_scope=research; physical 3D calibration is not certified"
  close $rc_meta
} elseif {!$skip_metrics && [grt::have_routes]} {
  puts "INFO(RC): No RCX deck, using global routing RC for final metrics"
  log_cmd estimate_parasitics -global_routing
  set rc_source global_route_estimate
} else {
  set rc_source none
  puts "INFO(RC): No RCX deck, no parasitics extracted"
}

# 6. Report final metrics and render the completed layout.
_configure_openroad_power_activity_for_eval
set finish_report ""
if {!$skip_metrics} {
  report_metrics 6 finish true true
  set finish_report $FINISH_REPORT
}
set cross_tier_stats [report_final_cross_tier_metrics $CROSS_TIER_REPORT $CROSS_TIER_SUMMARY]
log_cmd report_wire_length -detailed_route -summary
log_cmd report_wire_length -net {*} -detailed_route -file $WIRE_REPORT
_write_openroad_final_summary $SUMMARY_OUT $finish_report $WIRE_REPORT $cross_tier_stats $DRC_REPORT
puts "Final summary written to $SUMMARY_OUT"

pin3d_record_stage $design_in $rc_source

if {[pin3d_prepare_image_environment]} {
  if {[catch {log_cmd source $::env(OPENROAD_SCRIPTS_DIR)/save_images.tcl} err]} {
    puts "WARN(OR): failed to write final images: $err"
  }
}
if {[env_var_equals VISUALIZE_FINAL 1]} {
  gui::show
  gui::pause
}

exit
