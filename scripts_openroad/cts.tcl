# ============================================================
# cts.tcl
# Construct the clock tree on the configured owner tier.
# Input:  3_place.def, 3_place.sdc.
# Output: 4_0_cts.odb, 4_0_cts.def, 4_0_cts.v, 4_0_cts.sdc.
# Clock connectivity spans both dies. CTS and DPL use the CTS_LAYER view.
# CTS_ARGS replaces the generated CTS options. CTS_DPL_ARGS appends DPL
# options. SKIP_CTS_OWNER_REPAIR=1 skips inverter, clock-net and data repair.
# PIN3D_CTS_DPL_MAX_DISPLACEMENT sets owner-side DPL limits in microns.
# CLOCK_NETS gates both the native CTS option and the extra repair pass.
# CLOCK_INVERTERS and TIMING gate the other two repairs independently.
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
set stage_name  cts
set DEF_IN      [file join $RESULTS_DIR 3_place.def]
set SDC_IN      [file join $RESULTS_DIR 3_place.sdc]
set ODB_OUT     [file join $RESULTS_DIR 4_0_cts.odb]
set DEF_OUT     [file join $RESULTS_DIR 4_0_cts.def]
set V_OUT       [file join $RESULTS_DIR 4_0_cts.v]
set SDC_OUT     [file join $RESULTS_DIR 4_0_cts.sdc]
set IMAGE_OUT   [file join [_get REPORTS_DIR] images 4_0_cts.webp]

# Defaults are visible here. Optional buffer/clustering knobs override native
# auto-selection. A nonempty CTS_ARGS is the complete replacement list.
set skip_repair [stage_skip_repair SKIP_CTS_OWNER_REPAIR]
set skip_inverters [repair_step_skipped SKIP_CTS_OWNER_REPAIR_CLOCK_INVERTERS $skip_repair]
set skip_clock_nets [repair_step_skipped SKIP_CTS_OWNER_REPAIR_CLOCK_NETS $skip_repair]
set skip_timing [repair_step_skipped SKIP_CTS_OWNER_REPAIR_TIMING $skip_repair]
set cts_args [get_env_args CTS_ARGS]
if {[llength $cts_args] == 0} {
  set cts_args {-sink_clustering_enable}
  append_env_var cts_args CTS_BUF_DISTANCE -distance_between_buffers 1
  append_env_var cts_args CTS_BUF_LIST -buf_list 1
  append_env_var cts_args CTS_LIB_NAME -library 1
  append_env_var cts_args CTS_CLUSTER_SIZE -sink_clustering_size 1
  append_env_var cts_args CTS_CLUSTER_DIAMETER -sink_clustering_max_diameter 1
  if {!$skip_clock_nets && [legacy_repair_flag OPENROAD_CTS_REPAIR_CLOCK_NETS_IN_CTS 1]} {
    lappend cts_args -repair_clock_nets
  }
} elseif {$skip_clock_nets} {
  set cts_args [omit_repair_option $cts_args -repair_clock_nets]
}
set dpl_limits [_get PIN3D_CTS_DPL_MAX_DISPLACEMENT]
set dpl_args [concat [pin3d_detailed_placement_args $dpl_limits] [get_env_args CTS_DPL_ARGS]]
set padding [_get CELL_PAD_IN_SITES_DETAIL_PLACEMENT]
set repair_clock_inverters_enabled [legacy_repair_flag OPENROAD_CTS_REPAIR_CLOCK_INVERTERS]
set owner_repair_clock_nets [legacy_repair_flag OPENROAD_CTS_OWNER_REPAIR_CLOCK_NETS]

# 3. Load the full-stack pre-CTS checkpoint.
utl::set_metrics_stage "cts__{}"
load_design $DEF_IN $SDC_IN "Starting CTS"
set block [ord::get_db_block]
set has_signal_net 0
foreach net [$block getNets] {
  if {![$net isSpecial] && [llength [$net getITerms]]} {
    set has_signal_net 1
    break
  }
}
if {!$has_signal_net} {
  error "Missing components or signal nets in $DEF_IN. Export a connected placement DEF."
}
set input_locks [pin3d_capture_placement_locks]

set active_tier [or_cts_owner_tier]
set fixed_tier [or_cts_receive_tier]
set allow_net [pin3d_resolve_allow_net $active_tier]
or_cts_report_stage_banner "owner-tree" $active_tier $fixed_tier $allow_net
set frozen_cells [or_cts_freeze_tier $fixed_tier]

# 4. Build and optimize the owner-tier clock tree.
# The temporary masks allow CTS to reconnect clock pins on both dies.
# Explicit user locks still apply. Use POST_CTS_TCL for locks that should
# take effect only after the clock pins have been reconnected.
set failure_checkpoint ""
try {
  pin3d_with_tier_view $active_tier {
    log_cmd apply_tier_policy $active_tier -fixlib 1 -allow_net $allow_net \
      -skip_clock_nets 1 -inactive_cell_mask 0 -rebuild_rows 1
    pin3d_restore_placement_locks $input_locks
    report_cts_metrics cts before

    # 4a. Optional inverter repair, then clock-tree construction.
    if {!$skip_inverters && $repair_clock_inverters_enabled} {
      log_cmd repair_clock_inverters
    }
    log_cmd clock_tree_synthesis {*}$cts_args

    # 4b. Optional extra clock-net repair and legalization of the new clock cells.
    log_cmd set_placement_padding -global -left $padding -right $padding

    if {!$skip_clock_nets && $owner_repair_clock_nets} {
      log_cmd repair_clock_nets
    }
    set failure_checkpoint [file join $RESULTS_DIR 4_0_cts_error]
    log_cmd detailed_placement {*}$dpl_args
    utl::push_metrics_stage "cts__{}__owner_tree"
    log_cmd estimate_parasitics -placement
    utl::pop_metrics_stage
    log_cmd check_placement -verbose
    set failure_checkpoint ""

    # 4c. Protect the inactive tier only when running data-path repair.
    if {!$skip_timing} {
      _apply_inactive_tier_cell_dont_touch $active_tier 0
      pin3d_restore_placement_locks $input_locks
      set failure_checkpoint [file join $RESULTS_DIR 4_0_cts_timing_error]
      repair_timing_helper

      set failure_checkpoint [file join $RESULTS_DIR 4_0_cts_error]
      log_cmd detailed_placement {*}$dpl_args
      log_cmd estimate_parasitics -placement
      log_cmd check_placement -verbose
      set failure_checkpoint ""
    } else {
      puts "INFO(OR): skipping owner-tree repair_timing by request."
    }

    # 4d. Restore the inactive tier placement status.
    or_cts_restore_tier $frozen_cells
    set frozen_cells {}
    pin3d_restore_placement_locks $input_locks -release_tier_locks
    report_cts_metrics cts after

    source_env_var_if_exists POST_CTS_TCL
  }
} on error {message options} {
  or_cts_restore_tier $frozen_cells
  pin3d_restore_placement_locks $input_locks -release_tier_locks
  pin3d_clear_macro_halos
  # The scoped COVER view has been restored. Keep failure DBs full-stack
  # and retain the original error even if the diagnostic write fails.
  if {$failure_checkpoint ne ""} {
    if {[catch {or_cts_save_failure_checkpoint $failure_checkpoint} checkpoint_error]} {
      puts stderr "WARNING: Could not save $failure_checkpoint: $checkpoint_error"
    }
  }
  return -options $options $message
}

# 5. Publish the full-stack owner-tree checkpoint for the receive tier.
# The regular QoR report is for the completed full-stack checkpoint.
if {![env_var_equals SKIP_REPORT_METRICS 1]} {
  log_cmd estimate_parasitics -placement
  report_metrics 4 cts false true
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
