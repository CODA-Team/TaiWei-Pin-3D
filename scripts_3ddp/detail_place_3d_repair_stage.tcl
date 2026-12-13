# Build the private DEF consumed by native 3D DP. SKIP_3D_DP_REPAIR
# disables the two compatibility passes, keeping native placement intact.

source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/handoff_manager.tcl
set detail_place_3d_script_dir [file dirname [file normalize [info script]]]
source [file join $detail_place_3d_script_dir detail_place_3d_config.tcl]
source [file join $detail_place_3d_script_dir detail_place_3d_checks.tcl]
source [file join $detail_place_3d_script_dir detail_place_3d_repair.tcl]

set LOG_DIR [_get LOG_DIR]
set RESULTS_DIR [_get RESULTS_DIR]
set OBJECTS_DIR [_get OBJECTS_DIR]

set skip_repair [stage_skip_repair SKIP_3D_DP_REPAIR]
set skip_timing [repair_step_skipped SKIP_3D_DP_REPAIR_TIMING $skip_repair \
  [expr {![legacy_repair_flag OPENROAD_OPT_LG_ENABLE_REPAIR_DESIGN 1]}]]
set skip_ties [repair_step_skipped SKIP_3D_DP_REPAIR_TIE_FANOUT $skip_repair \
  [expr {![legacy_repair_flag OPENROAD_OPT_LG_ENABLE_TIE_FANOUT 1]}]]

set stage_paths [detail_place_3d_stage_paths $RESULTS_DIR $OBJECTS_DIR $LOG_DIR]
handoff_bind_stage_io $stage_paths
detail_place_3d_clear_stage_outputs $stage_paths
detail_place_3d_require_stage_inputs $stage_paths
load_design $DEF_IN $SDC_IN "Starting 3D DP compatibility repair"
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_view.tcl

set hbt_dir [file join $OBJECTS_DIR 3ddp]
file mkdir $hbt_dir
set pre_repair_def [file join $hbt_dir pre_repair.def]
file delete -force $pre_repair_def

if {!$skip_timing || !$skip_ties} {
  foreach tier {upper bottom} {
    3d_dp_run_tier_repair $tier $skip_timing $skip_ties
  }
}
pin3d_clear_macro_halos
log_cmd write_def $pre_repair_def
if {![file exists $pre_repair_def] || [file size $pre_repair_def] == 0} {
  error "3d_dp: failed to publish private DEF '$pre_repair_def'"
}
puts "INFO(3D_DP): published private DEF $pre_repair_def"
exit
