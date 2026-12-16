# ============================================================
# global_place_3d.tcl
# Global placement for both tiers using one in-memory 3D database.
# Input:  2_floorplan.def, 2_floorplan.sdc.
# Output: 3_global_place.{def,v,sdc} plus a native ODB for ord-legalize.
# Bootstrap uses full GPL passes on upper, upper, bottom. Then alternate
# upper and bottom for OUTER_ITERATIONS routability-driven rounds (default 1).
# INITIAL_PLACE_ARGS and GLOBAL_PLACE_ARGS append stage-local GPL options.
# ============================================================

# 1. Load utilities
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_view.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl

# Density and padding stay coupled to the lower-bound calculation. This
# stage leaves netlist masks alone, so timing-driven resizing is disabled.
proc pin3d_validate_gp_args {env_var extra_args} {
  foreach arg $extra_args {
    if {![sta::is_keyword_arg $arg]} {
      continue
    }
    foreach reserved {-density -pad_left -pad_right -timing_driven} {
      if {[string first $arg $reserved] == 0} {
        error "$env_var cannot set $reserved (received '$arg')"
      }
    }
    # FastRoute setup looks for the full native flag.
    if {$arg ne "-routability_driven" && [string first $arg "-routability_driven"] == 0} {
      error "$env_var must spell out -routability_driven (received '$arg')"
    }
  }
}

# Compute tier-local inputs and log the complete GPL invocation.
proc pin3d_global_placement_pass {tier args} {
  puts "\n===== Global placement tier: $tier ====="
  pin3d_with_tier_view $tier {
    log_cmd apply_tier_policy $tier -fixlib 1 -netlist_mask 0 -rebuild_rows 1
    set density [calculate_placement_density]
    set padding $::env(CELL_PAD_IN_SITES_GLOBAL_PLACEMENT)
    if {"-routability_driven" in $args} {
      log_cmd fastroute_setup
    }
    log_cmd global_placement -density $density \
      -pad_left $padding -pad_right $padding {*}$args
  }
  pin3d_metrics_invalidate_cache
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

set initial_place_args [get_env_args INITIAL_PLACE_ARGS]
set global_place_args  [get_env_args GLOBAL_PLACE_ARGS]
pin3d_validate_gp_args INITIAL_PLACE_ARGS $initial_place_args
pin3d_validate_gp_args GLOBAL_PLACE_ARGS $global_place_args
set iterations [_get OUTER_ITERATIONS 1]
if {![string is integer -strict $iterations] || $iterations < 0} {
  error "OUTER_ITERATIONS must be a non-negative integer"
}

# 3. Load the full floorplan checkpoint
load_design $DEF_IN $SDC_IN "Starting 3D global placement"
if {![llength [[ord::get_db_block] getInsts]]} {
  error "No components in $DEF_IN. Re-export the floorplan including unplaced cells."
}
utl::set_metrics_stage "place__initial__{}"
report_placement_metrics initial before

# 4. Run the three bootstrap passes.
# Upper initialization comprises two passes; capture it after the second.
pin3d_global_placement_pass upper {*}$initial_place_args
pin3d_global_placement_pass upper {*}$initial_place_args
pin3d_save_tier_image [file join $IMAGES_DIR 3_initial_upper.webp] placement upper
pin3d_global_placement_pass bottom {*}$initial_place_args
pin3d_save_tier_image [file join $IMAGES_DIR 3_initial_bottom.webp] placement bottom

# Initial placement is a logical substage. Report once after both dies.
report_placement_metrics initial after

# 5. Alternate the dies using routability-driven GPL.
# Each pass recomputes density for its own rows and physical view.
utl::set_metrics_stage "place__global_place__{}"
report_placement_metrics global_place before
for {set i 1} {$i <= $iterations} {incr i} {
  puts "\n===== Routability iteration $i/$iterations ====="
  foreach tier {upper bottom} {
    pin3d_global_placement_pass $tier -routability_driven {*}$global_place_args
    pin3d_save_tier_image [file join $IMAGES_DIR "3_global_place_iter_${i}_${tier}.webp"] placement $tier
  }
}

# 6. Publish the full-stack placement checkpoint.
report_placement_metrics global_place after
pin3d_clear_macro_halos
log_cmd write_db $ODB_OUT
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
file delete -- $ODB_OUT.stale

# Placement does not change timing constraints. Copy the input SDC verbatim
# because OpenSTA write_sdc does not preserve OpenROAD Tcl commands.
file copy -force $SDC_IN $SDC_OUT

exit
