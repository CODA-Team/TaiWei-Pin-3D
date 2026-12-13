# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-postroute-finalize | Reopen the owner's route with both tiers visible.
# Input  5_route.{def,v,sdc}
# Output <design>_postRoute.enc[.dat] for cds-restore
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/route_options.tcl

# 1. The owner ENC still contains COVER masters. Reimport the text pair
# with the full-stack routing LEFs supplied by Make.
set RESULTS_DIR [_get RESULTS_DIR]
set DEF_IN      [file join $RESULTS_DIR 5_route.def]
set V_IN        [file join $RESULTS_DIR 5_route.v]
set SDC_IN      [file join $RESULTS_DIR 5_route.sdc]
set ENC_OUT     [file join [_get OBJECTS_DIR] ${DESIGN}_postRoute.enc]

set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN

# 2. Restore routing settings and clocks without another route or ECO.
cds_apply_routing_layers
route_apply_router_setup [_get DETAILED_ROUTE_END_ITERATION 20]
route_propagate_clocks

# 3. Save the evaluation database and keep the owner's text files intact.
cds::log_cmd saveDesign $ENC_OUT
set PNG_OUT [cds_stage_image [file join [_get LOG_DIR] 5_route.png] route]
cds_write_stage_manifest $RESULTS_DIR postroute-finalize cds-postroute-finalize [dict create \
  def_in $DEF_IN v_in $V_IN sdc_in $SDC_IN enc_out $ENC_OUT png_out $PNG_OUT]
puts "CDS_ROUTE_COMPLETE 5_route"
exit
