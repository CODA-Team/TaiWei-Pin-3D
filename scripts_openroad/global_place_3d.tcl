# ============================================================
# global_place_3d.tcl (ord-global-place)
# Seed both dies from 2D physical synthesis. Run upper then bottom in one
# 3D database for each OUTER_ITERATIONS round. Keep the input netlist.
# Input:  2_floorplan.def/.sdc and ORD_PARTITION_INPUT.odb or .def for positions.
# Standalone exchanged floorplans use GPL to initialize missing coordinates.
# Output: 3_global_place.{odb,def,v,sdc} with the original timing constraints.
# GLOBAL_PLACE_ARGS appends GPL options. PIN3D_GP_TIMING_DRIVEN controls
# virtual timing weights. PIN3D_GP_PENALTY=auto estimates each die separately.
# ============================================================

# 1. Load utilities
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_view.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/gp_options.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/relative_gp.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/seed_penalty.tcl

# Compute tier-local inputs and log the complete GPL invocation.
proc pin3d_global_placement_pass {tier opt args} {
  puts "\n===== Global placement tier: $tier ====="
  pin3d_with_tier_view $tier {
    log_cmd apply_tier_policy $tier -fixlib 1 -netlist_mask 0 -rebuild_rows 1
    set density [calculate_placement_density]
    set padding [dict get $opt padding]
    log_cmd fastroute_setup
    lassign [::relative_gp::density_schedule $tier $density $opt] penalty max_phi
    set cmd [list log_cmd global_placement -density $density \
      -init_density_penalty $penalty -pad_left $padding -pad_right $padding \
      {*}$args -max_phi_coef $max_phi]
    # Virtual resizing alone still rebuilds trees in this OpenROAD revision.
    if {"-timing_driven" in $args} {
      ::relative_gp::with_timing_net_locks [ord::get_db_block] $cmd
    } else {
      {*}$cmd
    }
  }
}

# 2. Define stage files and options
set RESULTS_DIR [_get RESULTS_DIR]
set IMAGES_DIR  [file join [_get REPORTS_DIR] images]
set stage_name  global_place
set DEF_IN      [file join $RESULTS_DIR 2_floorplan.def]
set SDC_IN      [file join $RESULTS_DIR 2_floorplan.sdc]
set ODB_OUT     [file join $RESULTS_DIR 3_global_place.odb]
set DEF_OUT     [file join $RESULTS_DIR 3_global_place.def]
set V_OUT       [file join $RESULTS_DIR 3_global_place.v]
set SDC_OUT     [file join $RESULTS_DIR 3_global_place.sdc]

set opt [::relative_gp::options]
::relative_gp::log_options $opt
set SEED_IN [::relative_gp::seed_path $opt]
set iterations [dict get $opt iterations]
set global_place_args {}
if {[dict get $opt timing]} {
  lappend global_place_args -timing_driven -keep_resize_below_overflow 0
}
lappend global_place_args {*}[dict get $opt extra_args]

# 3. Load the full floorplan checkpoint
load_design $DEF_IN $SDC_IN "Starting 3D global placement"
if {![llength [[ord::get_db_block] getInsts]]} {
  error "No components in $DEF_IN. Re-export the floorplan including unplaced cells."
}
utl::set_metrics_stage "place__global_place__{}"
if {[_pin3d_metric_report_mode] ne "off"} {
  report_placement_metrics global_place before
}

# 4. Seed both tiers, keeping the 3D macros and rows. The seed is only a
# starting point for GPL. Measure timing and power on the finished placement.
if {$SEED_IN ne ""} {
  puts "INFO(GP): 2D seed $SEED_IN"
  ::relative_gp::seed [ord::get_db_block] $SEED_IN
} else {
  puts "INFO(GP): standalone 3D floorplan, initializing coordinates with GPL"
  foreach tier {upper bottom} {
    pin3d_with_tier_view $tier {
      log_cmd apply_tier_policy $tier -fixlib 1 -netlist_mask 0 -rebuild_rows 1
      log_cmd global_placement -skip_nesterov_place -density [calculate_placement_density]
    }
  }
}
for {set i 1} {$i <= $iterations} {incr i} {
  puts "\n===== Routability iteration $i/$iterations ====="
  foreach tier {upper bottom} {
    pin3d_global_placement_pass $tier $opt -routability_driven -skip_initial_place {*}$global_place_args
    pin3d_save_tier_image [file join $IMAGES_DIR "3_global_place_iter_${i}_${tier}.webp"] placement $tier
  }
}

# 5. Report on the full stack after both tier views have been restored.
pin3d_metrics_invalidate_cache
report_placement_metrics global_place after
pin3d_clear_macro_halos

# 6. Publish the placement checkpoint.
log_cmd write_db $ODB_OUT
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
file delete -- $ODB_OUT.stale

# Placement does not change timing constraints. Copy the input SDC verbatim
# because OpenSTA write_sdc does not preserve OpenROAD Tcl commands.
file copy -force $SDC_IN $SDC_OUT

pin3d_record_stage $DEF_IN placement_estimate $SEED_IN

exit
