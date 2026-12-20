# ============================================================
# cts_post.tcl
# Repair the receive side of the owner-built clock tree and data timing.
# Input:  4_0_cts.def, 4_0_cts.sdc.
# Output: 4_cts.odb, 4_cts.def, 4_cts.v, 4_cts.sdc.
# Repair the receive tier, opposite CTS_LAYER. CTS_POST_DPL_ARGS appends DPL
# options. SKIP_CTS_POST_REPAIR=1 skips receive clock-net and data repair.
# CLOCK_NETS and TIMING can also be skipped separately. Only an enabled
# timing repair adds a second legalization pass.
# PIN3D_CTS_POST_DPL_MAX_DISPLACEMENT applies to both passes unless
# PIN3D_CTS_POST_TIMING_DPL_MAX_DISPLACEMENT overrides the second.
# No second clock_tree_synthesis call: optimize the existing clock tree.
# ============================================================

# 1. Load utilities
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_opt_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/detailed_placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/cts_stage_common.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl

# 2. Define stage files and options
set LOG_DIR     [_get LOG_DIR]
set RESULTS_DIR [_get RESULTS_DIR]
set stage_name  cts-post
set DEF_IN      [file join $RESULTS_DIR 4_0_cts.def]
set SDC_IN      [file join $RESULTS_DIR 4_0_cts.sdc]
set ODB_OUT     [file join $RESULTS_DIR 4_cts.odb]
set DEF_OUT     [file join $RESULTS_DIR 4_cts.def]
set V_OUT       [file join $RESULTS_DIR 4_cts.v]
set SDC_OUT     [file join $RESULTS_DIR 4_cts.sdc]
set IMAGE_OUT   [file join [_get REPORTS_DIR] images 4_cts_post.webp]

set padding [_get CELL_PAD_IN_SITES_DETAIL_PLACEMENT]
set dpl_extra_args [get_env_args CTS_POST_DPL_ARGS]
set clock_limits [_get PIN3D_CTS_POST_DPL_MAX_DISPLACEMENT]
set timing_limits [_get PIN3D_CTS_POST_TIMING_DPL_MAX_DISPLACEMENT $clock_limits]
set clock_dpl_args [concat [pin3d_detailed_placement_args $clock_limits] $dpl_extra_args]
set timing_dpl_args [concat [pin3d_detailed_placement_args $timing_limits] $dpl_extra_args]
set skip_repair [stage_skip_repair SKIP_CTS_POST_REPAIR]
set skip_clock_nets [repair_step_skipped SKIP_CTS_POST_REPAIR_CLOCK_NETS $skip_repair]
set skip_timing [repair_step_skipped SKIP_CTS_POST_REPAIR_TIMING $skip_repair]

# 3. Load the owner-tree checkpoint and select the opposite die.
utl::set_metrics_stage "cts__{}"
load_design $DEF_IN $SDC_IN "Starting post-CTS optimization"
# A portable owner-tree handoff retains its original pre-CTS constraints.
set_propagated_clock [all_clocks]
set input_locks [pin3d_capture_placement_locks]

set active_tier [or_cts_receive_tier]
set fixed_tier [or_cts_owner_tier]
set allow_net [pin3d_resolve_allow_net $active_tier]
or_cts_report_stage_banner "receive-opt" $active_tier $fixed_tier $allow_net
set frozen_cells [or_cts_freeze_tier $fixed_tier]

# 4. Repair the receive tier of the existing tree.
# Allow both dies' clock ITerms to reconnect while only the receive tier
# is physically active; restore the inactive-cell mask before data repair.
set failure_checkpoint ""
try {
  pin3d_with_tier_view $active_tier {
    log_cmd apply_tier_policy $active_tier -fixlib 1 -allow_net $allow_net \
      -skip_clock_nets 1 -inactive_cell_mask 0 -rebuild_rows 1
    pin3d_restore_placement_locks $input_locks
    report_cts_metrics cts_post before

    # 4a. Always legalize and check the receive die, even without repair.
    utl::push_metrics_stage "cts__{}__pre_repair_timing"
    log_cmd estimate_parasitics -placement
    utl::pop_metrics_stage

    log_cmd set_placement_padding -global -left $padding -right $padding

    if {!$skip_clock_nets} {
      log_cmd repair_clock_nets
    }
    set failure_checkpoint [file join $RESULTS_DIR 4_cts_pre_timing_dpl_error]
    log_cmd detailed_placement {*}$clock_dpl_args
    log_cmd check_placement -verbose
    set failure_checkpoint ""
    log_cmd estimate_parasitics -placement

    # 4b. Protect the inactive tier during setup/hold repair.
    if {!$skip_timing} {
      _apply_inactive_tier_cell_dont_touch $active_tier 0
      pin3d_restore_placement_locks $input_locks
      set failure_checkpoint [file join $RESULTS_DIR 4_cts_post_timing_error]
      repair_timing_helper

      set failure_checkpoint [file join $RESULTS_DIR 4_cts_error]
      log_cmd detailed_placement {*}$timing_dpl_args
      log_cmd check_placement -verbose
      set failure_checkpoint ""
    } else {
      puts "INFO(OR): skipping post-CTS repair_timing by request."
    }

    # 4c. Restore the owner tier placement status.
    or_cts_restore_tier $frozen_cells
    set frozen_cells {}
    pin3d_restore_placement_locks $input_locks -release_tier_locks
    report_cts_metrics cts_post after
  }
} on error {message options} {
  or_cts_restore_tier $frozen_cells
  pin3d_restore_placement_locks $input_locks -release_tier_locks
  pin3d_clear_macro_halos
  # Write diagnostics after the full physical view has been restored.
  if {$failure_checkpoint ne ""} {
    if {[catch {or_cts_save_failure_checkpoint $failure_checkpoint} checkpoint_error]} {
      puts stderr "WARNING: Could not save $failure_checkpoint: $checkpoint_error"
    }
  }
  return -options $options $message
}

# 5. Publish the CTS checkpoint for full-stack global routing.
# The regular QoR report is for the completed full-stack checkpoint.
if {![env_var_equals SKIP_REPORT_METRICS 1]} {
  log_cmd estimate_parasitics -placement
  report_metrics 4 cts_post false true
}

pin3d_clear_macro_halos
# Bind new buffers before exporting. External readers do not run load_design.
pin3d_connect_existing_stdcell_pg
log_cmd write_db $ODB_OUT
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
log_cmd write_sdc $SDC_OUT
pin3d_append_cts_locks $SDC_OUT

pin3d_save_tier_image $IMAGE_OUT clock $active_tier

pin3d_record_stage $DEF_IN placement_estimate

exit
