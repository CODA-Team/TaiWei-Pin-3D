# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2019-2025, The OpenROAD Authors
# ============================================================
# tier_partition.tcl  (ord-tier-partition and cds-tier-partition, config2d.mk)
# Cadence builds the input ODB from its optimized 2D DEF and netlist first.
# Input:  2_3_physical_synth.odb and 1_synth.sdc by default.
# Output: partition.txt, sweep summary/plan and <design>_3D.fp.{def,v}.
# Sweep imbalance (UB) or target area fractions (BB). The IO policy
# controls scoring only. TritonPart always runs timing-aware with two parts.
# ============================================================
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/partition_io.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/json_lite.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/generate_3d_views_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_partition_helpers.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_partition_jobs.tcl

# 1. Input checkpoint and published artifacts.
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

# Block downstream use of stale results even if loading or validation fails.
set rank [_get PIN3D_PAR_RANK 0]
if {$rank == 0} {
  file mkdir $out_dir
  partition_write $incomplete $ODB_IN
}

# 2. Select the sweep. UB fixes the split at 50/50. BB adds delta to
# tier 0 and subtracts it from tier 1, keeping the original scoring target.
set count [partition_integer PAR_BAL_ITERATION 11 2]
set seed [partition_seed]
set job_plan [partition_job_plan $count]
set jobs [dict get $job_plan jobs]
set threads [dict get $job_plan threads_per_job]
if {$jobs > 1} { log_cmd set_thread_count $threads }
puts "INFO: TritonPart points=$count seed=$seed jobs=$jobs threads_per_job=$threads"
set extra_args [get_env_args TIER_PARTITION_ARGS]
partition_validate_solver_args $extra_args
set geometry [partition_hb_geometry]
set pin_cut_policy [_get PIN3D_PARTITION_IO_POLICY legacy]
if {$pin_cut_policy ni {legacy assigned}} {
  error "PIN3D_PARTITION_IO_POLICY must be legacy or assigned"
}
set fixed_side [_get PIN_PARTITION_MODE_B 0]
if {$fixed_side ni {0 1}} { error "PIN_PARTITION_MODE_B must be 0 or 1" }
lassign [partition_ub_bounds] lo hi
set center_bb [_get PAR_SCALE_FACTOR]
if {$center_bb eq ""} {
  set mode UB_SWEEP
  set target_balance {0.500000 0.500000}
  set points [partition_ub_points $lo $hi $count]
} else {
  set mode BB_SWEEP
  set target_balance $center_bb
  set delta_lo [partition_number PAR_BB_DELTA_LO [_get PAR_BB_DELTA_LO 0.01]]
  set delta_hi [partition_number PAR_BB_DELTA_HI [_get PAR_BB_DELTA_HI 0.06]]
  set fixed_ub [partition_number PAR_BB_UB [_get PAR_BB_UB 1.0]]
  set points [partition_bb_points $target_balance $delta_lo $delta_hi $count $fixed_ub]
}

# 3. Load the 2D database. Only feedback and its RC-matched control
# estimate placement RC. The HB budget uses the 2D die area and 3D pitch.
load_design $ODB_IN $SDC_IN "Timing-aware TritonPart sweep"
set estimate_rc [expr {[_get PIN3D_IO_FEEDBACK 0] || [_get PIN3D_PARTITION_ESTIMATE_RC 0]}]
if {$estimate_rc} { log_cmd estimate_parasitics -placement }
lassign [get_die_wh_area_um2] die_w die_h die_area
set budget [partition_cut_budget $geometry $die_area]
puts [format {INFO %s: DIE w=%.3fum h=%.3fum area=%.3fum^2} [_ts] $die_w $die_h $die_area]
partition_log_budget $budget

if {$rank == 0} {
  set plan "PARTITION SWEEP @ [_ts]\ninput_odb=$ODB_IN\ninput_sdc=$SDC_IN\n"
  append plan "mode=$mode N=$count seed=$seed timing_aware=true\n"
  append plan "jobs=$jobs threads_per_job=$threads\n"
  append plan "estimate_placement_rc=$estimate_rc\npin_cut_policy=$pin_cut_policy\n"
  append plan "target_balance=$target_balance\nmode_b_pin_partition=$fixed_side\n"
  append plan "target_cut=[dict get $budget target] tol=[dict get $budget tol]\n"
  append plan "budget=$budget\nTIER_PARTITION_ARGS=$extra_args\n"
  foreach point $points { append plan "point=$point\n" }
  partition_write $plan_file $plan
  puts "INFO: mode=$mode N=$count plan=$plan_file"
}

# 4. Run TritonPart once per point with a common seed. Each idle process
# takes the next point. Both IO policies are scored on the same assignment.
set trials [partition_run_queue [info script] $job_plan $rank point $points {
  set sol [file join $out_dir "part.[dict get $point tag].seed$seed.txt"]
  file delete -- $sol
  log_cmd triton_part_design -num_parts 2 \
    -balance_constraint [dict get $point ub] -base_balance [dict get $point base_balance] \
    -seed $seed -solution_file $sol -timing_aware_flag true {*}$extra_args

  set parts [::pin3d::parse_partition_file $sol]
  set ratios [partition_area_balance $parts $target_balance]
  set pin_side $fixed_side
  if {$mode eq "BB_SWEEP"} { set pin_side [partition_pin_side $point $ratios] }
  set counts [partition_cut_counts $parts $pin_cut_policy $pin_side]
  set score [partition_feasibility [dict get $counts $pin_cut_policy] $budget]
  set candidate [dict merge $point $ratios $score [dict create \
    seed $seed solution_file $sol pin_partition $pin_side pin_cut_policy $pin_cut_policy \
    cut_counts $counts target_balance $target_balance]]
  list $candidate
}]
# Only the coordinator continues. Prefer feasible points. BB ranks area
# error before cut count. Equal scores keep the original sweep order.
set best [partition_select_winner $trials $points $mode $budget]

# 5. Record the winning solver metrics before any tier-local tie changes.
if {![dict get $best feasible]} {
  puts "WARNING: No candidate met the HB budget (target=[dict get $budget target], tolerance=[dict get $budget tol]). Publishing cut=[dict get $best cut] with best_feasible=0."
}
set summary [dict merge $budget $job_plan [dict create mode $mode seed $seed timing_aware true \
  input_odb $ODB_IN input_sdc $SDC_IN estimate_placement_rc $estimate_rc \
  pin_cut_policy $pin_cut_policy best_legacy_cut [dict get $best cut_counts legacy] \
  best_assigned_cut [dict get $best cut_counts assigned] N $count PAR_BAL_LO $lo PAR_BAL_HI $hi \
  PAR_SCALE_FACTOR $center_bb target_balance $target_balance TIER_PARTITION_ARGS $extra_args \
  solution_file [dict get $best solution_file] sweep_dir $out_dir plan_file $plan_file]]
foreach key {tag ub base_balance pin_partition cut feasible abs_diff ratio0 ratio1 balance_err} {
  dict set summary best_$key [dict get $best $key]
}

# 6. Map the winner in memory, move or duplicate ties, then publish both views.
# Keep the solver's raw labels in partition.txt for reproducible restarts.
set winner [dict get $best solution_file]
set mapping [partition_map_views $winner $mapped_def $mapped_v]
dict set summary mapping $mapping
# Scoring can intentionally put all ports on one side. Report the physical
# partition estimate using the per-port labels regardless of that policy.
dict set summary pre_mapping_cross_tier_nets [dict get $best cut_counts assigned]
puts "INFO: selection_policy=$pin_cut_policy selection_cut=[dict get $best cut] pre_mapping_cross_tier_nets=[dict get $best cut_counts assigned]"
file copy -force $winner $final_sol
partition_write $final_sum $summary
file delete -- $incomplete

puts [format {INFO %s: FINAL mode=%s best_tag=%s ub=%.6f base_balance=%s pin_partition=%d target_balance=%s cut=%d feasible=%s area_ratio={%.6f %.6f} target_balance_err=%.6f seed=%d -> %s} \
  [_ts] $mode [dict get $best tag] [dict get $best ub] [dict get $best base_balance] \
  [dict get $best pin_partition] \
  [dict get $best target_balance] [dict get $best cut] [dict get $best feasible] \
  [dict get $best ratio0] [dict get $best ratio1] [dict get $best balance_err] $seed $final_sol]
puts [format {INFO %s: summary=%s} [_ts] $final_sum]
flush stdout

exit
