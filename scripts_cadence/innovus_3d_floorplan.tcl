# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-3d-floorplan | Build a shared outline from the mapped 3D netlist.
# Input  <design>_3D.fp.v, 1_synth.sdc
# Output 2_3_floorplan_3d.def, 2_3_floorplan_3d.v
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/floorplan_utils.tcl

# 1. Start from mapped masters without carrying over 2D coordinates.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set V_IN        [file join $RESULTS_DIR ${DESIGN}_3D.fp.v]
set SDC_IN      [file join $RESULTS_DIR 1_synth.sdc]
set DEF_OUT     [file join $RESULTS_DIR 2_3_floorplan_3d.def]
set V_OUT       [file join $RESULTS_DIR 2_3_floorplan_3d.v]
set PNG_OUT     [file join $LOG_DIR 2_3_floorplan_3d.png]
set floorplan_args [cds_args CDS_FLOORPLAN_ARGS]

set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN

# 2. Size the core for the larger tier. Utilization is a percentage.
set utilization [_get CORE_UTILIZATION 60]
set aspect      [_get CORE_ASPECT_RATIO [_get ASPECT_RATIO 1.0]]
set margins     [_get CORE_MARGIN 0]
set site        [_get PLACE_SITE]
set target_util [expr {double($utilization) / 100.0}]
lassign [tier::core_wh_for_max_tier_util $target_util $aspect] width height upper_area bottom_area
puts "INFO(CDS): Tier area (um^2) upper=$upper_area bottom=$bottom_area"
puts "INFO(CDS): Target core (um) width=$width height=$height utilization=$utilization%"

# 3. Align complete rows to the absolute site grid used by OpenROAD.
# Explicit row creation preserves the first row's power rail orientation.
lassign [cds::floorplan_geometry $site $width $height $margins] outline row_box
cds::log_cmd floorPlan -d $outline -siteOnly $site -noSnapToGrid {*}$floorplan_args
cds::log_cmd deleteRow -all
cds::log_cmd createRow -noCheck -site $site -area $row_box
cds::log_cmd deleteTrack
cds::log_cmd generateTracks
foreach layer [cds_args CDS_RDL_LAYERS] {
  tier::create_rdl_tracks $layer
}

# 4. IO reads the floorplan and netlist together with the original SDC.
cds::log_cmd defOut -floorplan $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
cds::require_outputs [list $DEF_OUT $V_OUT]
set PNG_OUT [cds_stage_image $PNG_OUT floorplan]
cds_write_stage_manifest $RESULTS_DIR floorplan-3d cds-3d-floorplan [dict create \
  v_in $V_IN sdc_in $SDC_IN def_out $DEF_OUT v_out $V_OUT png_out $PNG_OUT]
exit
