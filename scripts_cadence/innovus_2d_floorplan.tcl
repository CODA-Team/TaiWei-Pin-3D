# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-floorplan | Build the 2D floorplan before physical synthesis.
# Input  1_synth.v, 1_synth.sdc
# Output 2_1_floorplan.def (cell connectivity stays in 1_synth.v)
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl

set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set V_IN        [file join $RESULTS_DIR 1_synth.v]
set SDC_IN      [file join $RESULTS_DIR 1_synth.sdc]
set DEF_OUT     [file join $RESULTS_DIR 2_1_floorplan.def]
set PNG_OUT     [file join $LOG_DIR 2_1_floorplan.png]

# 1. Keep the same 2D MMMC views and user SDC through preCTS.
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN

# 2. The design sets utilization in percent and margins in microns.
set percent [_get CORE_UTILIZATION 60]
if {![string is double -strict $percent] || !($percent > 0 && $percent <= 100)} {
  error "CORE_UTILIZATION must be greater than 0 and at most 100 percent"
}
set margins [cds_core_margins [_get CORE_MARGIN 0]]
cds::log_cmd floorPlan -r [_get CORE_ASPECT_RATIO 1.0] [expr {$percent / 100.0}] \
  {*}$margins {*}[cds_args CDS_PREPLACE_FLOORPLAN_ARGS]
cds::log_cmd generateTracks

# 3. IO always starts from this unplaced floorplan.
cds::log_cmd defOut -floorplan $DEF_OUT
cds::require_outputs [list $DEF_OUT]
set PNG_OUT [cds_stage_image $PNG_OUT floorplan]
cds_write_stage_manifest $RESULTS_DIR floorplan-2d cds-floorplan [dict create \
  v_out $V_IN sdc_out $SDC_IN def_out $DEF_OUT png_out $PNG_OUT]
file delete -- [file join $RESULTS_DIR 2_1_floorplan.incomplete]
exit
