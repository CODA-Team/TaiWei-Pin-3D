# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-final | Evaluate the routed text checkpoint using native RC or SPEF.
# Input  5_route.def/.v/.sdc and optional CDS_FINAL_SPEF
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
set PNG_OUT     [file join $LOG_DIR 6_final.png]
set CSV_OUT     [file join $LOG_DIR final_metrics.csv]
set SUMMARY_OUT [file join $LOG_DIR innovus_final_summary.txt]
set RC_OUT      [file join $LOG_DIR extraction_config.txt]
set PICTURE_DIR [file join $LOG_DIR final]
set si_aware    [cds_boolean CDS_SI_AWARE 1]
set final_rc_mode [string tolower [_get CDS_FINAL_RC_MODE native]]
set final_spef [_get CDS_FINAL_SPEF [file join $RESULTS_DIR 6_final.spef]]
if {$final_rc_mode ni {native spef}} { error "CDS_FINAL_RC_MODE must be native or spef" }

# 2. Import the full routed design, including signal and supply routing.
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN
# The text handoff retains the original SDC. Propagate the routed clocks so
# report_power sees the real load even when a clock port directly drives flops.
route_propagate_clocks

# 3. Native mode keeps MMMC corners. An explicit SPEF must cover both corners.
cds_prepare_report_rows
cds::log_cmd setDelayCalMode -siAware [expr {$si_aware ? "true" : "false"}]
if {$final_rc_mode eq "spef"} {
  cds_validate_final_spef $final_spef $DEF_IN $V_IN
  cds::log_cmd spefIn -rc_corner Cmax $final_spef
  cds::log_cmd spefIn -rc_corner Cmin $final_spef
}
file mkdir $LOG_DIR
cds_write_extraction_config $RC_OUT $final_rc_mode $cds_rc_mode $si_aware $final_spef

# 4. Report timing, power, signal and all-net DRC, connectivity and bond metrics.
cds::log_cmd set_default_switching_activity -seq_activity 0.2
set PNG_OUT [cds_stage_image $PNG_OUT route]
source $::env(CADENCE_SCRIPTS_DIR)/extract_report.tcl
cds::log_cmd extract_report -postRoute -outdir $LOG_DIR \
  -write_csv $CSV_OUT -write_summary $SUMMARY_OUT
cds::require_outputs [list $CSV_OUT $SUMMARY_OUT $RC_OUT]
cds_dump_final_pictures $PICTURE_DIR

# 5. Register the completed reports for GUI inspection.
cds_write_stage_manifest $RESULTS_DIR final cds-final [dict create \
  def_in $DEF_IN v_in $V_IN sdc_in $SDC_IN png_out $PNG_OUT \
  rc_out $RC_OUT csv_out $CSV_OUT summary_out $SUMMARY_OUT mode postRoute]
cds_pause_for_visualization
exit
