# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-restore | Evaluate native post-route corners from the Innovus database.
# Input  <design>_postRoute.enc.dat and 5_route.v/.sdc, or 5_route.def/.v/.sdc
# Output final_metrics.csv, innovus_final_summary.txt, extraction_config.txt and reports
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/final_rc.tcl
source $::env(CADENCE_SCRIPTS_DIR)/route_options.tcl

# 1. Resolve the routed inputs and report paths.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set DEF_IN      [file join $RESULTS_DIR 5_route.def]
set V_IN        [file join $RESULTS_DIR 5_route.v]
set SDC_IN      [file join $RESULTS_DIR 5_route.sdc]
set ENC_IN      [file join [_get OBJECTS_DIR] ${DESIGN}_postRoute.enc.dat]
set PNG_OUT     [file join $LOG_DIR 6_final.png]
set CSV_OUT     [file join $LOG_DIR final_metrics.csv]
set SUMMARY_OUT [file join $LOG_DIR innovus_final_summary.txt]
set RC_OUT      [file join $LOG_DIR extraction_config.txt]
set PICTURE_DIR [file join $LOG_DIR final]
set si_aware    [cds_boolean CDS_SI_AWARE 1]

# 2. Prefer the saved route and ECO state. Only a missing ENC permits DEF import.
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_require_files $V_IN $SDC_IN
if {[file isdirectory $ENC_IN] || [file isfile $ENC_IN]} {
  cds_init_globals $V_IN
  cds::log_cmd restoreDesign $ENC_IN $DESIGN
  # restoreDesign may have changed the runtime process used for LEF RC.
  cds_set_runtime_process
  _common_setup
} else {
  puts "INFO(CDS): Routed ENC unavailable; reading $DEF_IN"
  cds_load_design $V_IN $SDC_IN $DEF_IN
  # Only the ENC carries the clock propagation state from routing.
  route_propagate_clocks
}

# 3. Use the restored native corners even if cds-final was configured for SPEF.
cds_prepare_report_rows
cds::log_cmd setDelayCalMode -siAware [expr {$si_aware ? "true" : "false"}]
file mkdir $LOG_DIR
cds_write_extraction_config $RC_OUT native $cds_rc_mode $si_aware

# 4. Report timing, power, signal and all-net DRC, connectivity and bond metrics.
cds::log_cmd set_default_switching_activity -seq_activity 0.2
set PNG_OUT [cds_stage_image $PNG_OUT route]
source $::env(CADENCE_SCRIPTS_DIR)/extract_report.tcl
cds::log_cmd extract_report -postRoute -outdir $LOG_DIR \
  -write_csv $CSV_OUT -write_summary $SUMMARY_OUT
cds::require_outputs [list $CSV_OUT $SUMMARY_OUT $RC_OUT]
cds_dump_final_pictures $PICTURE_DIR

# 5. Register the completed reports for GUI inspection.
cds_write_stage_manifest $RESULTS_DIR final-restore cds-restore [dict create \
  def_in $DEF_IN v_in $V_IN sdc_in $SDC_IN enc_in $ENC_IN png_out $PNG_OUT \
  rc_out $RC_OUT csv_out $CSV_OUT summary_out $SUMMARY_OUT mode postRoute_restore]
cds_pause_for_visualization
exit
