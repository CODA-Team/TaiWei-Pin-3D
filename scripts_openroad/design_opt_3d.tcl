# ============================================================
# design_opt_3d.tcl (ord-design-opt)
# Input:  3_legalize.odb (native) or .def (exchange), plus 3_legalize.sdc.
# Output: 3_place.{odb,def,v,sdc} for CTS.
# Improve and repair upper, then bottom. Measure timing on the full stack.
# Each tier gets at most one electrical cleanup and one final legalization.
# SKIP_DESIGN_OPT_REPAIR disables RSZ and tie repair. High-fanout input
# trees have independent switches. Internal async trees require DRV repair.
# ============================================================

# 1. Load utilities
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/design_opt_options.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_view.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_opt_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/pdn_macro_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/prects_utils.tcl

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
set improve_args [dict get $opt improve_args]
set repair_args [dict get $opt init_repair_args]
set cleanup_args [dict get $opt post_repair_args]
set margins_changed [expr {$repair_args ne $cleanup_args}]
set run_design [expr {![dict get $opt skip_design]}]
set run_timing [expr {![dict get $opt skip_timing]}]
set run_ties [expr {![dict get $opt skip_ties]}]
set local_trees [legacy_repair_flag PIN3D_LOCAL_TREE_ENABLE 1]
set tie_separation 5  ;# microns
if {$local_trees} {
  source $::env(OPENROAD_SCRIPTS_DIR)/tier_local_tree.tcl
}

# 3. Read the connected DEF when the native ODB is missing or marked stale.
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

# 4. Setup repair and optional power recovery. Both use full-stack timing.
# Return whether setup ran. Only a fresh measurement can show what it changed.
proc ::pin3d::prects::repair_setup {tier pct} {
  set target [margin $pct]
  set ws [sta::worst_slack -max]
  set needed [expr {[sta::worst_slack_vertex max] ni {"" NULL} && $ws < $target}]
  puts "INFO(OR): design_opt tier=$tier setup_ws=$ws target=$target repair_setup=$needed"
  if {!$needed} { return 0 }

  # An absolute SETUP_SLACK_MARGIN is already included in repair_timing_args.
  set args {-setup}
  if {$pct ne "" && $target > 0} {
    set value [format "%.6g" $target]
    puts [format "INFO(OR): pre-CTS setup_margin=%s (%.3g%% of min clock period)" $value $pct]
    lappend args -setup_margin $value
  }
  log_cmd repair_timing {*}[repair_timing_args {*}$args]
  log_cmd estimate_parasitics -placement
  return 1
}

# Optional downsizing stops on a failed guard or the first unchanged pass.
proc ::pin3d::prects::recover_power {tier opt} {
  set power [dict get $opt recover_power]
  if {$power == 0 || ![llength [all_clocks]]} { return 0 }
  set reserve [expr {max(0.0, [margin [dict get $opt post_setup_margin_pct]])}]
  set args [list -recover_power $power -verbose]
  append_env_var args MATCH_CELL_FOOTPRINT -match_cell_footprint 0
  set changed 0
  for {set i 1} {$i <= [dict get $opt recover_power_iters]} {incr i} {
    if {![power_allowed $reserve]} { break }
    set edited [log_cmd repair_timing {*}$args]
    puts "INFO(OR): design_opt recover_power tier=$tier iter=$i changed=$edited"
    if {!$edited} { break }
    set changed 1
    log_cmd estimate_parasitics -placement
  }
  return $changed
}

# 5. Optimize one die at a time. Only driver names survive a tier switch.
set pending_branches {}
foreach tier {upper bottom} {
  set tag 3_design_opt_$tier
  set allow_net [pin3d_resolve_allow_net $tier]
  pin3d_with_tier_view $tier {
    log_cmd apply_tier_policy $tier -fixlib 1 -allow_net $allow_net -rebuild_rows 1
    pin3d_restore_placement_locks $input_locks
    log_cmd set_placement_padding -global -left $padding -right $padding

    # 5a. Improve wirelength before timing repair. Keep 2D buffers by default.
    log_cmd improve_placement {*}$improve_args
    log_cmd optimize_mirroring
    if {[dict get $opt remove_buffers]} {
      log_cmd estimate_parasitics -placement
      log_cmd remove_buffers
    }

    # 5b. Group input loads before measuring electrical violations.
    # PIN3D_PORT_TREE_ENABLE=0 keeps the report but inserts no port buffers.
    if {$local_trees} {
      log_cmd pin3d_build_local_trees_for_tier $tier -report [file join $REPORTS_DIR $tag.local_tree.rpt]
      pin3d_connect_existing_stdcell_pg
    }
    if {$run_design || $run_timing} {
      log_cmd estimate_parasitics -placement
      sta::max_fanout_min_slack  ;# Prime the fanout checker before counting.
      set entry [::pin3d::prects::electrical_counts]
    }

    # 5c. Internal async nets can already have buffers between the port and loads.
    if {$run_design && $local_trees} {
      set added [::pin3d_local_tree::build_async_trees $tier \
        [::pin3d::prects::async_drivers $entry $pending_branches] $input_locks pending_branches]
      puts "INFO(OR): async_branch tier=$tier buffers=$added"
      if {$added} {
        pin3d_connect_existing_stdcell_pg
        pin3d_metrics_invalidate_cache
        log_cmd estimate_parasitics -placement
      }
    }

    # 5d. Long wires may need repair even when all electrical checks pass.
    if {$run_design} {
      log_cmd repair_design {*}$repair_args
      log_cmd estimate_parasitics -placement
    }

    # 5e. Track new overloads on this die across setup repair.
    if {$run_timing} {
      lassign [::pin3d::prects::setup_snapshot $tier $opt] electrical drivers_before
      set setup_pct [dict get $opt setup_margin_pct]
      set ran_setup [::pin3d::prects::repair_setup $tier $setup_pct]
      set after_setup $electrical
      if {$ran_setup} { set after_setup [::pin3d::prects::electrical_counts] }
      set new_overload [expr {$run_design && $ran_setup
        && [::pin3d::prects::has_new_overload $tier $drivers_before $after_setup]}]
      set recovered [::pin3d::prects::recover_power $tier $opt]

      # 5f. Allow one electrical cleanup. Revisit setup only after an edit.
      set cleanup [expr {$run_design && ($new_overload || $recovered || $margins_changed)}]
      puts "INFO(OR): design_opt tier=$tier entry={$entry} electrical={$electrical} setup={$after_setup} retry=$new_overload recovered=$recovered cleanup=$cleanup"
      set recheck $recovered
      if {$cleanup} {
        set previous [::pin3d::prects::timing_state]
        log_cmd repair_design {*}$cleanup_args
        log_cmd estimate_parasitics -placement
        set recheck [expr {$recovered || [::pin3d::prects::cleanup_changed $previous $after_setup]}]
      }
      if {$recheck} {
        if {$recovered} { set setup_pct [dict get $opt post_setup_margin_pct] }
        ::pin3d::prects::repair_setup $tier $setup_pct
      }
    }

    # 5g. Repair ties with this tier's library, then legalize and check once.
    if {$run_ties} {
      foreach spec [list $::env(TIELO_CELL_AND_PORT) $::env(TIEHI_CELL_AND_PORT)] {
        log_cmd repair_tie_fanout -separation $tie_separation [pin3d_tie_lib_pin $spec]
      }
    }
    pin3d_connect_existing_stdcell_pg
    set limits [_get PIN3D_DPL_MAX_DISPLACEMENT_[string toupper $tier]]
    log_cmd detailed_placement {*}[pin3d_detailed_placement_args $limits] {*}[dict get $opt dpl_extra_args]
    log_cmd check_placement -verbose
  }
  pin3d_metrics_invalidate_cache
  pin3d_save_tier_image [file join $IMAGES_DIR $tag.webp] design_opt $tier
}

# 6. Restore input protections, report once and publish the full stack for CTS.
pin3d_restore_placement_locks $input_locks -release_tier_locks
report_placement_metrics design_opt after
pin3d_clear_macro_halos
log_cmd write_db $ODB_OUT
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
file copy -force $SDC_IN $SDC_OUT
pin3d_record_stage $design_in placement_estimate

exit
