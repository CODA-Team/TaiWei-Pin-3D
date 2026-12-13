# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-cts-finalize | Publish the clock tree for signal routing.
# Input  4_1_cts_receive_opt.def/.v/.sdc
# Output 4_cts.def/.v/.sdc
# This pass preserves clock routing and adds signal NETS to the DEF.
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/cts_stage_common.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tier_cell_policy.tcl

# 1. Select the input and output checkpoints.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set OBJECTS_DIR [_get OBJECTS_DIR]
set DEF_IN      [file join $RESULTS_DIR 4_1_cts_receive_opt.def]
set V_IN        [file join $RESULTS_DIR 4_1_cts_receive_opt.v]
set SDC_IN      [file join $RESULTS_DIR 4_1_cts_receive_opt.sdc]
set DEF_OUT     [file join $RESULTS_DIR 4_cts.def]
set V_OUT       [file join $RESULTS_DIR 4_cts.v]
set SDC_OUT     [file join $RESULTS_DIR 4_cts.sdc]
set ENC_OUT     [file join $OBJECTS_DIR ${DESIGN}_cts_finalize.enc]
set PNG_OUT     [file join $LOG_DIR 4_3_cts_finalize.png]

# 2. Import the text checkpoint with LEF_FILES_CTS_FINALIZE. Make uses the
# receive view by default. Routing later reloads both ordinary views.
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN
source $::env(CADENCE_SCRIPTS_DIR)/tier_metrics.tcl

cds_apply_routing_layers
cts_apply_common_ccopt_setup
cds_stage_metrics [file join $LOG_DIR cts_finalize.nets] -clock_only 1

# 3. Preserve clock wires and signal connectivity for either router.
cds::log_cmd defOut -netlist -floorplan -routing $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
file copy -force $SDC_IN $SDC_OUT
cds::log_cmd saveDesign $ENC_OUT
cds::require_outputs [list $DEF_OUT $V_OUT $SDC_OUT]
set PNG_OUT [cds_stage_image $PNG_OUT clock]
cds_write_stage_manifest $RESULTS_DIR cts-finalize cds-cts-finalize [dict create \
  def_in $DEF_IN v_in $V_IN sdc_in $SDC_IN def_out $DEF_OUT v_out $V_OUT \
  sdc_out $SDC_OUT enc_out $ENC_OUT png_out $PNG_OUT owner_tier [cts_owner_tier] receive_tier [cts_receive_tier]]
puts "CDS_CTS_COMPLETE 4_cts"
exit
