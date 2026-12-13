# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2019-2025, The OpenROAD Authors
# ============================================================
# tier_partition_experiment.tcl  (ord-test-partition, config2d.mk)
# Multi-seed imbalance sweep on the same 2D ODB/SDC as ord-tier-partition.
# Score internal cuts only. PAR_LOG_ONLY=1 leaves result files untouched.
# A normal run publishes partition.txt and the plan/summary in this variant.
# ============================================================
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/partition_io.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/json_lite.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/generate_3d_views_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_partition_helpers.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_partition_jobs.tcl

# 1. Input checkpoint and optional outputs.
set RESULTS_DIR [_get RESULTS_DIR]
set input_name [_get ORD_PARTITION_INPUT 2_3_physical_synth]
set ODB_IN [file join $RESULTS_DIR "${input_name}.odb"]
set SDC_IN [file join $RESULTS_DIR 1_synth.sdc]
set out_dir [file join $RESULTS_DIR partition_sweep]
set plan_file [file join $RESULTS_DIR partition.simple_plan.txt]
set final_sol [file join $RESULTS_DIR partition.txt]
set final_sum [file join $RESULTS_DIR partition.result.tcl]
set mapped_def [file join $RESULTS_DIR "${::env(DESIGN_NAME)}_3D.fp.def"]
set mapped_v   [file join $RESULTS_DIR "${::env(DESIGN_NAME)}_3D.fp.v"]
set incomplete [file join $RESULTS_DIR partition.incomplete]
set log_only [_get PAR_LOG_ONLY 0]
if {$log_only ni {0 1}} { error "PAR_LOG_ONLY must be 0 or 1" }

# Block downstream use of stale results even if loading or validation fails.
set rank [_get PIN3D_PAR_RANK 0]
if {$rank == 0 && !$log_only} {
  file mkdir $out_dir
  partition_write $incomplete $ODB_IN
}

# 2. One explicit seed, or consecutive seeds at each point.
set extra_args [get_env_args TIER_PARTITION_ARGS]
partition_validate_solver_args $extra_args
set geometry [partition_hb_geometry]
if {[_get PAR_SEED] ne ""} {
  set base_seed [partition_seed]
  set seeds_per_point 1
} else {
  set base_seed [partition_integer PAR_FIXED_SEED 1 0]
  set seeds_per_point [partition_integer PAR_SEEDS_PER_POINT 10 1]
}
set last_seed [expr {$base_seed + $seeds_per_point - 1}]
if {$last_seed > 2147483647} { error "TritonPart seed range exceeds signed 32-bit integers" }

# Optionally narrow the UB sweep around a reference, within the hard bounds.
set count [partition_integer PAR_BAL_ITERATION 11 2]
set job_plan [partition_job_plan $count]
set jobs [dict get $job_plan jobs]
set threads [dict get $job_plan threads_per_job]
if {$jobs > 1} { log_cmd set_thread_count $threads }
puts "INFO: TritonPart experiment points=$count jobs=$jobs threads_per_job=$threads"
lassign [partition_ub_bounds] hard_lo hard_hi
set lo $hard_lo
set hi $hard_hi
if {[_get PAR_BAL_REF] ne "" || [_get PAR_BAL_HALFSPAN] ne ""} {
  set ref [partition_number PAR_BAL_REF [_get PAR_BAL_REF]]
  set halfspan [expr {abs([partition_number PAR_BAL_HALFSPAN [_get PAR_BAL_HALFSPAN]])}]
  set lo [expr {max($hard_lo, $ref - $halfspan)}]
  set hi [expr {min($hard_hi, $ref + $halfspan)}]
}
set points [partition_ub_points $lo $hi $count]
set step [expr {($hi - $lo) / double($count - 1)}]
set balances [lmap point $points { format %.6f [dict get $point ub] }]

# 3. Calculate the same area budget as the production sweep.
load_design $ODB_IN $SDC_IN "TritonPart seed experiment"
lassign [get_die_wh_area_um2] die_w die_h die_area
set budget [partition_cut_budget $geometry $die_area]
partition_log_budget $budget
puts "INFO: internal cuts only, base_seed=$base_seed seeds_per_point=$seeds_per_point points=$balances"
if {!$log_only && $rank == 0} {
  set plan "SIMPLE PARTITION SWEEP @ [_ts]\ninput_odb=$ODB_IN\ninput_sdc=$SDC_IN\n"
  append plan "hard_lo=$hard_lo hard_hi=$hard_hi eff_lo=$lo eff_hi=$hi\n"
  append plan "N=$count step=$step points=[join $balances ,]\n"
  append plan "pin_cut_policy=internal timing_aware=true base_seed=$base_seed seeds_per_point=$seeds_per_point\n"
  append plan "jobs=$jobs threads_per_job=$threads\n"
  append plan "budget=$budget\nTIER_PARTITION_ARGS=$extra_args"
  partition_write $plan_file $plan
}

# 4. Leave TritonPart's base balance at its native default for this experiment.
# Each log-only trial has its own temporary file, even for simultaneous seeds.
set trials [partition_run_queue [info script] $job_plan $rank point $points {
  set balance [format %.6f [dict get $point ub]]
  set ub [expr {double($balance)}]
  set candidates {}
  for {set seed $base_seed} {$seed <= $last_seed} {incr seed} {
    if {$log_only} {
      close [file tempfile sol]
    } else {
      set sol [file join $out_dir "part.ub$balance.seed$seed.txt"]
      file delete -- $sol
    }
    try {
      log_cmd triton_part_design -num_parts 2 -balance_constraint $ub \
        -seed $seed -solution_file $sol -timing_aware_flag true {*}$extra_args
      set parts [::pin3d::parse_partition_file $sol]
      set cut [dict get [partition_cut_counts $parts internal] internal]
    } finally {
      if {$log_only} { file delete -- $sol }
    }
    set score [partition_feasibility $cut $budget]
    lappend candidates [dict merge $score [dict create ub $ub seed $seed solution_file $sol]]
  }
  set candidates
}]
set best [partition_select_winner $trials $points UB_SWEEP $budget $seeds_per_point]

# 5. Keep the machine-readable FINAL line for seed launchers.
if {$log_only} {
  puts [format {FINAL %s balance=%.6f seed=%d cut=%d feasible=%s abs_diff=%d} \
    [_ts] [dict get $best ub] [dict get $best seed] [dict get $best cut] \
    [dict get $best feasible] [dict get $best abs_diff]]
} else {
  set summary [dict merge $budget $job_plan $best [dict create \
    base_seed $base_seed last_seed $last_seed seeds_per_point $seeds_per_point input_odb $ODB_IN input_sdc $SDC_IN \
    pin_cut_policy internal timing_aware true \
    hard_lo $hard_lo hard_hi $hard_hi eff_lo $lo eff_hi $hi step $step points $balances \
    balance [dict get $best ub] TIER_PARTITION_ARGS $extra_args]]
  # Map the optimized 2D database directly. Keep the solver's raw labels.
  set winner [dict get $best solution_file]
  set mapping [partition_map_views $winner $mapped_def $mapped_v]
  dict set summary mapping $mapping
  file copy -force $winner $final_sol
  partition_write $final_sum $summary
  file delete -- $incomplete
  puts [format {INFO %s: FINAL best balance=%.6f seed=%d cut=%d feasible=%s -> %s} \
    [_ts] [dict get $best ub] [dict get $best seed] [dict get $best cut] [dict get $best feasible] $final_sol]
  puts "INFO: summary=$final_sum"
}
exit
