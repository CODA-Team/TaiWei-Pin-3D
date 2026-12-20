# ============================================================
# global_route.tcl
# Initial full-stack routing followed by optional per-tier repair.
# Input:  4_cts.def, 4_cts.sdc (full 3D LEF view).
# Output: 5_1_grt.odb, 5_1_grt.sdc, route.guide.
# GLOBAL_ROUTE_ARGS applies to initial and incremental GRT. User guide and
# congestion report paths apply only to the first pass. The stage controls
# incremental boundaries, per-repair reports and the final route.guide.
# TIMING_DRIVEN_ROUTING=1 adds -resistance_aware to every GRT call.
# SKIP_GRT_REPAIR=1 skips the per-tier design/setup/hold repairs.
# SKIP_GRT_REPAIR_TIMING=1 skips both SETUP and HOLD, leaving DESIGN alone.
# SKIP_GRT_REPAIR falls back to the legacy SKIP_INCREMENTAL_REPAIR, then 0.
# Electrical repair gets its own reroute. Setup and hold share a reroute
# when at least one runs. Skipped phases consume no DPL or route budget.
# Post-repair displacement budgets use the same units and fallback as DPL.
# ============================================================

# 1. Load utilities
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/detailed_placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_opt_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/global_route_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/deleteRoutingObstructions.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/write_ref_sdc.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl

# Run a reroute boundary after repair. GRT can clear optimization locks, so
# reapply the same policy before DPL and after the routes are refreshed.
proc pin3d_reroute_repaired_tier {tier allow_net input_locks limits route_args report_path} {
  log_cmd global_route {*}$route_args -start_incremental
  pin3d_apply_route_masks $allow_net $tier $input_locks
  pin3d_detailed_placement_for_tier $tier $limits
  log_cmd global_route {*}$route_args -end_incremental -congestion_report_file $report_path
  pin3d_apply_route_masks $allow_net $tier $input_locks
  log_cmd estimate_parasitics -global_routing
}

# 2. Define stage files and options
# stage_name is used in tier-DPL failure checkpoint names.
set LOG_DIR           [_get LOG_DIR]
set RESULTS_DIR       [_get RESULTS_DIR]
set REPORTS_DIR       [_get REPORTS_DIR]
set IMAGES_DIR        [file join $REPORTS_DIR images]
set stage_name        route-global

# CTS checkpoint
set DEF_IN            [file join $RESULTS_DIR 4_cts.def]
set SDC_IN            [file join $RESULTS_DIR 4_cts.sdc]

# Canonical outputs for DRT and auxiliary routing artifacts.
set ODB_OUT           [file join $RESULTS_DIR 5_1_grt.odb]
set SDC_OUT           [file join $RESULTS_DIR 5_1_grt.sdc]
set GUIDES_OUT        [file join $RESULTS_DIR route.guide]
set REF_SDC_OUT       [file join $RESULTS_DIR updated_clks.sdc]
set CONGESTION_REPORT [file join $REPORTS_DIR congestion.rpt]

# Mark this attempt incomplete before option parsing. DRT rejects a checkpoint with
# this marker, even if an older successful GRT database still exists.
set gr_incomplete [file rootname $ODB_OUT].incomplete
close [open $gr_incomplete w]

set route_args [global_route_args]
set incremental_route_args [pin3d_incremental_route_args $route_args]
set skip_repair [stage_skip_repair SKIP_GRT_REPAIR]
set skip_design [repair_step_skipped SKIP_GRT_REPAIR_DESIGN $skip_repair]
set skip_timing [repair_step_skipped SKIP_GRT_REPAIR_TIMING $skip_repair]
set skip_setup  [repair_step_skipped SKIP_GRT_REPAIR_SETUP $skip_timing]
set skip_hold   [repair_step_skipped SKIP_GRT_REPAIR_HOLD $skip_timing]
set run_timing  [expr {!$skip_setup || !$skip_hold}]
if {!$skip_design} {
  set design_repair_args [concat [repair_design_args] [get_env_args REPAIR_DESIGN_ARGS]]
  set post_design_limits [_get PIN3D_POST_DESIGN_DPL_MAX_DISPLACEMENT]
}
if {$run_timing} {
  set post_timing_limits [_get PIN3D_POST_TIMING_DPL_MAX_DISPLACEMENT]
}
set padding [_get CELL_PAD_IN_SITES_DETAIL_PLACEMENT]

# 3. Load the CTS checkpoint
utl::set_metrics_stage "globalroute__{}"
load_design $DEF_IN $SDC_IN "Start global route"

# 4. Prepare and route the full stack
# Initialize the CTS owner's site, rows and tier-specific library choices.
# Return to both physical tiers before pin access and routing.
set owner_tier [or_cts_owner_tier]
pin3d_with_tier_view $owner_tier {
  log_cmd apply_tier_policy $owner_tier -fixlib 1 -netlist_mask 0 -rebuild_rows 1
}
# Clear block-level routing obstructions before the optional user route hook.
deleteRoutingObstructions
source_env_var_if_exists PRE_GLOBAL_ROUTE_TCL
set input_locks [pin3d_capture_placement_locks]

# Start with both tiers visible and preserve input dont_touch constraints.
pin3d_apply_route_masks all release $input_locks

# Load routing-layer/capacity settings, then compute pin access and route
# both tiers together, without custom pre-route buffer-tree insertion.
log_cmd source $::env(FASTROUTE_TCL)
log_cmd pin_access
try {
  log_cmd global_route -congestion_report_file $CONGESTION_REPORT {*}$route_args
} on error {message options} {
  # Preserve the native routing error and write separate diagnostic artifacts.
  # Always attempt the failure ODB; the diagnostic SDC is optional.
  # Do not overwrite the canonical checkpoint or clear the incomplete marker.
  set failed_root [file join $RESULTS_DIR 5_1_grt-failed]
  if {[catch {write_db "${failed_root}.odb"} diagnostic_error]} {
    puts stderr "WARNING: Could not save failed GR database: $diagnostic_error"
  }
  if {![env_var_exists_and_non_empty GENERATE_ARTIFACTS_ON_FAILURE]
      || $::env(GENERATE_ARTIFACTS_ON_FAILURE)} {
    if {[catch {write_sdc "${failed_root}.sdc"} diagnostic_error]} {
      puts stderr "WARNING: Could not save failed GR constraints: $diagnostic_error"
    }
  }
  return -options $options $message
}

# 5. Post-GRT repair (upper, then bottom)
# Set padding for legalization of repaired cells. Use propagated CTS clocks
# and global-route RC rather than placement-estimated parasitics.
log_cmd set_placement_padding -global -left $padding -right $padding
set_propagated_clock [all_clocks]
log_cmd estimate_parasitics -global_routing
# Honor the optional design-level list of prohibited cells.
if {[env_var_exists_and_non_empty DONT_USE_CELLS]} {
  set_dont_use $::env(DONT_USE_CELLS)
}

if {!$skip_design || $run_timing} {
  foreach tier {upper bottom} {
    puts "INFO(OR): global-route incremental repair active_tier=$tier"
    # Resolve net scope once. The same effective class is used after each
    # router/resizer boundary, including in PIN3D_ALLOW_NET_FLOW=off runs.
    set allow_net [pin3d_resolve_allow_net $tier]
    pin3d_with_tier_view $tier {
      log_cmd apply_tier_policy $tier -fixlib 1 -netlist_mask 0 -rebuild_rows 1
    }
    pin3d_apply_route_masks $allow_net $tier $input_locks

    # 5a. Repair electrical rules, then legalize, reroute and refresh RC.
    # The native congestion-recovery hook uses this phase's DPL budget too.
    if {!$skip_design} {
      set ::pin3d_grt_dpl_limits $post_design_limits
      log_cmd repair_design {*}$design_repair_args
      pin3d_reroute_repaired_tier $tier $allow_net $input_locks $post_design_limits $incremental_route_args \
        [file join $REPORTS_DIR "congestion_post_repair_design_${tier}.rpt"]
    }

    # 5b. Restore tier masks and input locks after each resizer phase.
    if {$run_timing} {
      set ::pin3d_grt_dpl_limits $post_timing_limits
      if {!$skip_setup} {
        repair_timing_helper -setup
        pin3d_apply_route_masks $allow_net $tier $input_locks
      }
      if {!$skip_hold} {
        repair_timing_helper -hold
        pin3d_apply_route_masks $allow_net $tier $input_locks
      }
      pin3d_reroute_repaired_tier $tier $allow_net $input_locks $post_timing_limits $incremental_route_args \
        [file join $REPORTS_DIR "congestion_post_repair_timing_${tier}.rpt"]
    }

    # 5c. Capture the repaired tier after legalization and rerouting.
    pin3d_save_tier_image [file join $IMAGES_DIR "5_1_grt_repair_${tier}.webp"] design_opt $tier
  }

  unset ::pin3d_grt_dpl_limits
} else {
  puts "INFO(OR): skipping global-route incremental repair by request"
}

# 6. Release tier restrictions, retaining user locks even when
#    incremental repair was skipped. Publish only the completed route.
pin3d_apply_route_masks all release $input_locks
log_cmd estimate_parasitics -global_routing
report_metrics 5 global_route true false
log_cmd write_guides $GUIDES_OUT
pin3d_clear_macro_halos
log_cmd write_db $ODB_OUT
log_cmd write_sdc $SDC_OUT

pin3d_record_stage $DEF_IN global_route_estimate

# The auxiliary reference redefines a clock. Generate it only after saving
# the real DRT constraints, so the reference cannot change their waveform.
log_cmd write_ref_sdc $REF_SDC_OUT

# The canonical checkpoint is complete only after all writes succeed.
if {![info exists ::env(PIN3D_RECORD_TARGET)]} { file delete -- $gr_incomplete }

pin3d_save_stage_image [file join $IMAGES_DIR 5_1_grt_congestion.webp] congestion

exit
