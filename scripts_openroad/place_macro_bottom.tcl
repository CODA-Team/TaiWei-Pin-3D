# ============================================================
# place_macro_bottom.tcl
# Place bottom-tier macros in a separate OpenROAD process.
# Input:  2_5_place_macro_upper.def/.sdc (full LEF).
# Output: 2_5_place_macro_bottom.def/.v/.sdc, with unchanged constraints.
# ============================================================

# 1. Load utilities
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/floorplan_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_view.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl

# 2. Define stage files
set RESULTS_DIR [_get RESULTS_DIR]
set IMAGES_DIR  [file join [_get REPORTS_DIR] images]
set stage_name  macro-bottom
set DEF_IN      [file join $RESULTS_DIR 2_5_place_macro_upper.def]
set SDC_IN      [pin3d_checkpoint_sdc $DEF_IN]
set DEF_OUT     [file join $RESULTS_DIR 2_5_place_macro_bottom.def]
set V_OUT       [file join $RESULTS_DIR 2_5_place_macro_bottom.v]
set IMAGE_OUT   [file join $IMAGES_DIR 2_5_place_macro_bottom.webp]

# 3. Load the full 3D design. Temporarily expose only the bottom tier to
#    the macro placer; the upper tier keeps its geometry and connectivity.
load_design $DEF_IN $SDC_IN "Starting macro placement bottom"
pin3d_with_tier_view bottom {
  log_cmd apply_tier_policy bottom -fixlib 1 -netlist_mask 0
  source $::env(OPENROAD_SCRIPTS_DIR)/place_macro_util.tcl
  pin3d_save_stage_image $IMAGE_OUT macro bottom
}

# 4. Publish the original stage checkpoint with both master views restored.
pin3d_clear_macro_halos
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
file copy -force $SDC_IN [file rootname $DEF_OUT].sdc
exit
