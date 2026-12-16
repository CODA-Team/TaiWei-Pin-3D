# ============================================================
# design_opt_3d.tcl
# Improve, rebuffer, repair DRV/setup, and re-legalize each die before CTS.
# Input:  3_legalize.odb (native) or 3_legalize.def (exchange), plus 3_legalize.sdc.
# Output: 3_place.odb, 3_place.def, 3_place.v, 3_place.sdc.
# Upper then bottom. DESIGN_OPT_IMPROVE_ARGS, REPAIR_DESIGN_ARGS and
# DESIGN_OPT_DPL_ARGS append options to their respective commands.
# SKIP_DESIGN_OPT_REPAIR=1 skips buffer cleanup, electrical repair, pre-CTS
# timing repair and tie repair on both dies. PIN3D_LOCAL_TREE_ENABLE
# independently controls local buffer trees.
# ============================================================

# 1. Load utilities
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/design_opt_options.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/detailed_placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_opt_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/pdn_macro_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl

# Compute setup margin as a percentage of the minimum defined clock period
# in the design active UI/SDC time unit (e.g. ns for Nangate45, ps for ASAP7).
proc pin3d_compute_pct_setup_margin {pct} {
  if {$pct == 0} {
    return 0.0
  }
  set min_period ""
  foreach clk [all_clocks] {
    set period [get_property $clk period]
    if {[string is double -strict $period] && $period > 0.0} {
      if {$min_period eq "" || $period < $min_period} {
        set min_period $period
      }
    }
  }
  if {$min_period eq ""} {
    return 0.0
  }
  return [expr {$min_period * ($pct / 100.0)}]
}

# Run pre-CTS setup timing repair, computing a period-scaled setup margin when
# SETUP_SLACK_MARGIN is not explicitly set.
proc pin3d_run_prects_setup_repair {margin_pct} {
  if {$margin_pct eq ""} {
    repair_timing_helper -setup
    return
  }
  set margin [pin3d_compute_pct_setup_margin $margin_pct]
  set margin_str [format "%.6g" $margin]
  puts [format "INFO(OR): pre-CTS setup_margin=%s (%.3g%% of min clock period)" $margin_str $margin_pct]
  if {$margin > 0.0} {
    repair_timing_helper -setup -setup_margin $margin_str
  } else {
    repair_timing_helper -setup
  }
}

# 2. Define stage files and options
set RESULTS_DIR [_get RESULTS_DIR]
set REPORTS_DIR [_get REPORTS_DIR]
set IMAGES_DIR  [file join $REPORTS_DIR images]
set stage_name  design_opt
set ODB_IN      [file join $RESULTS_DIR 3_legalize.odb]
set DEF_IN      [file join $RESULTS_DIR 3_legalize.def]
set SDC_IN      [file join $RESULTS_DIR 3_legalize.sdc]
set ODB_OUT     [file join $RESULTS_DIR 3_place.odb]
set DEF_OUT     [file join $RESULTS_DIR 3_place.def]
set V_OUT       [file join $RESULTS_DIR 3_place.v]
set SDC_OUT     [file join $RESULTS_DIR 3_place.sdc]

set opt [pin3d_design_opt_options]
pin3d_log_design_opt_options $opt
set padding [_get CELL_PAD_IN_SITES_DETAIL_PLACEMENT]
set enable_local_tree [_pin3d_boolean_env PIN3D_LOCAL_TREE_ENABLE 1]
if {$enable_local_tree} { source $::env(OPENROAD_SCRIPTS_DIR)/tier_local_tree.tcl }
set tie_separation 5

# 3. Load the legalized checkpoint and preserve input protections.
# Native restarts retain the database. Imported checkpoints have only a
# connected DEF. Never substitute an older ODB from a different producer.
set design_in $ODB_IN
if {![file isfile $ODB_IN] || [file exists $ODB_IN.stale]} {
  set design_in $DEF_IN
}
load_design $design_in $SDC_IN "Starting 3D design optimization"
set input_locks [pin3d_capture_placement_locks]
utl::set_metrics_stage "place__design_opt__{}"
report_placement_metrics design_opt before

# 4. Optimize and re-legalize one die at a time.
# Keep both dies in the database while the active tier placement view,
# libraries and optimization masks are selected.
foreach tier {upper bottom} {
  set tag 3_design_opt_$tier
  set allow_net [pin3d_resolve_allow_net $tier]
  pin3d_with_tier_view $tier {
    log_cmd apply_tier_policy $tier -fixlib 1 -allow_net $allow_net -rebuild_rows 1
    pin3d_restore_placement_locks $input_locks
    log_cmd set_placement_padding -global -left $padding -right $padding

    # 4a. Improve an already legal placement BEFORE timing repair so pure-HPWL
    # swaps cannot undo setup closure.
    log_cmd improve_placement {*}[dict get $opt improve_args]
    log_cmd optimize_mirroring

    # 4b. Refresh placement parasitics after DPO moves, then strip stale
    # 2D-placed buffers on the active tier before rebuilding 3D-placed trees.
    # Zero-argument remove_buffers honors FIXED and dont_touch on the inactive
    # tier, SDC-constrained clocks, and port feedthroughs.
    if {[dict get $opt remove_buffers]} {
      log_cmd estimate_parasitics -placement
      log_cmd remove_buffers
    }

    # 4c. Build high-fanout input trees on this tier, independently of electrical repair.
    if {$enable_local_tree} {
      log_cmd pin3d_build_local_trees_for_tier $tier -report [file join $REPORTS_DIR $tag.local_tree.rpt]
      pin3d_connect_existing_stdcell_pg
    }
    log_cmd estimate_parasitics -placement

    # 4d. Electrical design-rule repair with placement-to-route headroom.
    if {![dict get $opt skip_design]} {
      log_cmd repair_design {*}[dict get $opt init_repair_args]
    } else {
      puts "INFO(OR): repair_design disabled"
    }

    # 4e. Pre-CTS setup timing repair (period-scaled margin) and optional
    # guarded power recovery.
    if {![dict get $opt skip_timing]} {
      log_cmd estimate_parasitics -placement
      pin3d_run_prects_setup_repair [dict get $opt setup_margin_pct]

      set recover_power [dict get $opt recover_power]
      if {$recover_power > 0} {
        for {set iter 1} {$iter <= [dict get $opt recover_power_iters]} {incr iter} {
          log_cmd estimate_parasitics -placement
          set changed [log_cmd repair_timing -recover_power $recover_power -verbose]
          puts "INFO(OR): design_opt recover_power tier=$tier iter=$iter changed=$changed"
          if {!$changed} {
            break
          }
        }
        # Guard against GRT slew/cap rebound caused by aggressive downsizing.
        if {![dict get $opt skip_design]} {
          log_cmd estimate_parasitics -placement
          log_cmd repair_design {*}[dict get $opt post_repair_args]
        }
        log_cmd estimate_parasitics -placement
        pin3d_run_prects_setup_repair [dict get $opt post_setup_margin_pct]
      }
    } else {
      puts "INFO(OR): pre-CTS repair_timing disabled"
    }

    # 4f. Replicate the active tier tie cells using the existing 5 um separation.
    if {![dict get $opt skip_ties]} {
      foreach spec [list $::env(TIELO_CELL_AND_PORT) $::env(TIEHI_CELL_AND_PORT)] {
        log_cmd repair_tie_fanout -separation $tie_separation [pin3d_tie_lib_pin $spec]
      }
    } else {
      puts "INFO(OR): repair_tie_fanout disabled"
    }

    # 4g. Reconnect PG, then legalize and check the resulting placement once.
    pin3d_connect_existing_stdcell_pg
    set limits [_get PIN3D_DPL_MAX_DISPLACEMENT_[string toupper $tier]]
    log_cmd detailed_placement {*}[pin3d_detailed_placement_args $limits] {*}[dict get $opt dpl_extra_args]
    log_cmd check_placement -verbose
  }
  pin3d_metrics_invalidate_cache
  pin3d_save_tier_image [file join $IMAGES_DIR $tag.webp] design_opt $tier
}

# 5. Publish the optimized full-stack placement for CTS.
pin3d_restore_placement_locks $input_locks -release_tier_locks
report_placement_metrics design_opt after
pin3d_clear_macro_halos
log_cmd write_db $ODB_OUT

# Carry the original SDC (including OpenROAD Tcl commands) unchanged.
file copy -force $SDC_IN $SDC_OUT
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT

exit
