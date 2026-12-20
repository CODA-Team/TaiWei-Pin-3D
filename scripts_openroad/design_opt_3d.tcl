# ============================================================
# design_opt_3d.tcl
# Improve placement, repair DRV/setup and re-legalize each die before CTS.
# Input:  3_legalize.odb (native) or 3_legalize.def (exchange), plus 3_legalize.sdc.
# Output: 3_place.odb, 3_place.def, 3_place.v, 3_place.sdc.
# Upper then bottom. Keep input buffers by default. Repair electrical limits
# once, meet setup if needed, and allow at most one cleanup before DPL.
# DESIGN_OPT_IMPROVE_ARGS, REPAIR_DESIGN_ARGS and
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
source $::env(OPENROAD_SCRIPTS_DIR)/prects_utils.tcl

# These two passes use full-stack timing. The active tier policy limits edits.
namespace eval ::pin3d::prects {
  proc repair_setup {tier pct} {
    set ws [sta::worst_slack -max]
    set target [margin $pct]
    set needed [expr {[sta::worst_slack_vertex max] ni {"" NULL} && $ws < $target}]
    puts "INFO(OR): design_opt tier=$tier setup_ws=$ws target=$target repair_setup=$needed"
    if {!$needed} { return 0 }

    set args {-setup}
    if {$pct ne ""} {
      set value [format "%.6g" $target]
      puts [format "INFO(OR): pre-CTS setup_margin=%s (%.3g%% of min clock period)" $value $pct]
      if {$target > 0} { lappend args -setup_margin $value }
    }
    repair_timing_helper {*}$args
    log_cmd estimate_parasitics -placement
    return 1
  }

  # Require the configured post-recovery slack reserve on the full
  # stack and stop as soon as an electrical or timing guard fails.
  proc recover_power {tier opt} {
    set power [dict get $opt recover_power]
    if {$power == 0 || ![llength [all_clocks]]} { return 0 }
    set reserve [expr {max(0.0, [margin [dict get $opt post_setup_margin_pct]])}]
    set options [list -recover_power $power -verbose]
    append_env_var options MATCH_CELL_FOOTPRINT -match_cell_footprint 0
    set recovered 0
    for {set iter 1} {$iter <= [dict get $opt recover_power_iters]} {incr iter} {
      if {[sta::worst_slack -max] < $reserve || [sta::worst_slack_vertex max] in {"" NULL}
          || [sta::worst_slack -min] < 0 || [electrical_counts] ne {0 0 0}} {
        break
      }
      set changed [log_cmd repair_timing {*}$options]
      puts "INFO(OR): design_opt recover_power tier=$tier iter=$iter changed=$changed"
      if {!$changed} { break }
      set recovered 1
      log_cmd estimate_parasitics -placement
    }
    return $recovered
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
set run_design [expr {![dict get $opt skip_design]}]
set run_timing [expr {![dict get $opt skip_timing]}]
set enable_local_tree [legacy_repair_flag PIN3D_LOCAL_TREE_ENABLE 1]
if {$enable_local_tree} { source $::env(OPENROAD_SCRIPTS_DIR)/tier_local_tree.tcl }
set tie_separation 5  ;# microns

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
if {[_pin3d_metric_report_mode] ne "off"} {
  report_placement_metrics design_opt before
}

# 4. Optimize and re-legalize one die at a time.
# Keep both dies in the database while the active tier placement view,
# libraries and optimization masks are selected.
# Only driver names may cross a tier switch. Start clean on every run.
set pending_branches {}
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

    # 4b. Preserve the input buffers unless removal was explicitly requested.
    if {[dict get $opt remove_buffers]} {
      log_cmd estimate_parasitics -placement
      log_cmd remove_buffers
    }

    # 4c. Build high-fanout input trees on this tier, independently of electrical repair.
    if {$enable_local_tree} {
      log_cmd pin3d_build_local_trees_for_tier $tier -report [file join $REPORTS_DIR $tag.local_tree.rpt]
      pin3d_connect_existing_stdcell_pg
    }

    # 4d. Use current RC for repair decisions. Long wires can need repair
    # even with zero DRVs. Prime the fanout checker before counting.
    if {$run_design || $run_timing} {
      log_cmd estimate_parasitics -placement
      sta::max_fanout_min_slack
      set entry [::pin3d::prects::electrical_counts]
    }
    if {$run_design} {
      if {$enable_local_tree} {
        set added [::pin3d::prects::async_trees $tier [::pin3d::prects::overloaded_drivers $entry] \
          $input_locks pending_branches]
        puts "INFO(OR): async_branch tier=$tier buffers=$added"
        if {$added} {
          pin3d_connect_existing_stdcell_pg
          pin3d_metrics_invalidate_cache
          log_cmd estimate_parasitics -placement
        }
      }
      log_cmd repair_design {*}[dict get $opt init_repair_args]
      log_cmd estimate_parasitics -placement
    }

    # 4e. A pre-existing violation on either die is not a reason to loop.
    # After setup, only new active drivers, a power edit or a change in
    # margins justify one cleanup pass.
    if {$run_timing} {
      set electrical [::pin3d::prects::electrical_counts]
      if {$run_design} {
        set before [::pin3d::prects::local_overloads $tier $electrical]
      }
      set pct [dict get $opt setup_margin_pct]
      set ran_setup [::pin3d::prects::repair_setup $tier $pct]
      set after $electrical
      if {$ran_setup} { set after [::pin3d::prects::electrical_counts] }
      set retry [expr {$run_design && $ran_setup
        && [::pin3d::prects::has_new_overload $tier $before $after]}]
      set recovered [::pin3d::prects::recover_power $tier $opt]
      set cleanup [expr {$run_design && ($retry || $recovered
        || [dict get $opt init_repair_args] ne [dict get $opt post_repair_args])}]
      puts "INFO(OR): design_opt tier=$tier entry={$entry} electrical={$electrical} setup={$after} retry=$retry recovered=$recovered cleanup=$cleanup"

      # Do not repeat setup if cleanup left every observable unchanged.
      set recheck $recovered
      if {$cleanup} {
        set previous [::pin3d::prects::timing_state]
        log_cmd repair_design {*}[dict get $opt post_repair_args]
        log_cmd estimate_parasitics -placement
        set recheck [expr {$recovered || [rsz::repair_design_buffer_count] != 0
          || [::pin3d::prects::timing_state] ne $previous
          || [::pin3d::prects::electrical_counts] ne $after}]
        if {!$recheck} {
          puts "INFO(OR): design_opt tier=$tier stop=unchanged_after_cleanup"
        }
      }
      if {$recovered} { set pct [dict get $opt post_setup_margin_pct] }
      if {$recheck} { ::pin3d::prects::repair_setup $tier $pct }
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

# 5. Restore the full stack and report after both placement checks.
pin3d_restore_placement_locks $input_locks -release_tier_locks
report_placement_metrics design_opt after
pin3d_clear_macro_halos

# 6. Publish the CTS input. Preserve embedded OpenROAD commands in the SDC.
log_cmd write_db $ODB_OUT
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
file copy -force $SDC_IN $SDC_OUT

pin3d_record_stage $design_in placement_estimate

exit
