# Database-free GP settings shared by preflight, ord-show-config and OpenROAD.
namespace eval ::relative_gp {
  proc options {} {
    set timing [_get PIN3D_GP_TIMING_DRIVEN 1]
    set penalty [_get PIN3D_GP_PENALTY auto]
    set iterations [_get OUTER_ITERATIONS 1]
    set padding [_get CELL_PAD_IN_SITES_GLOBAL_PLACEMENT]
    if {$timing ni {0 1}} {
      error "PIN3D_GP_TIMING_DRIVEN must be 0 or 1"
    }
    if {$penalty ne "auto" && (![string is double -strict $penalty]
        || !($penalty >= 8e-5 && $penalty < Inf))} {
      error "PIN3D_GP_PENALTY must be auto or a finite number >= 8e-5"
    }
    if {![string is integer -strict $iterations] || $iterations < 1} {
      error "OUTER_ITERATIONS must be a positive integer"
    }
    if {![string is integer -strict $padding] || $padding < 0} {
      error "CELL_PAD_IN_SITES_GLOBAL_PLACEMENT must be a nonnegative integer"
    }
    if {[llength [get_env_args INITIAL_PLACE_ARGS]]} {
      error "INITIAL_PLACE_ARGS does not apply to 2D relative initialization"
    }

    set stage [dict create timing $timing penalty $penalty iterations $iterations \
      padding $padding partition_input [_get ORD_PARTITION_INPUT 2_3_physical_synth]]
    return [dict merge $stage [native_options [get_env_args GLOBAL_PLACE_ARGS]]]
  }

  # Share the grid and growth cap with the density estimator. Keep all other
  # GPL arguments as Tcl list elements, including list-valued options.
  proc native_options {extra} {
    # Reject native overrides (including prefixes) that change the seed,
    # the die's density or the virtual-only timing policy.
    set reserved {-density -pad_left -pad_right -timing_driven -disable_timing_driven
      -keep_resize_below_overflow -init_density_penalty -skip_initial_place
      -initial_place_max_iter -force_center_initial_place -skip_nesterov_place
      -incremental -routability_driven -disable_routability_driven -skip_io}
    set args {}
    # Normalize abbreviated keys and use the last value, as OpenSTA does.
    set bins ""
    set phi ""
    for {set i 0} {$i < [llength $extra]} {incr i} {
      set arg [lindex $extra $i]
      if {![string match -* $arg] || [string is double -strict $arg]} {
        lappend args $arg
        continue
      }
      foreach key $reserved {
        if {[string first $arg $key] == 0} {
          error "GLOBAL_PLACE_ARGS cannot override $key ($arg)"
        }
      }
      if {[string first $arg -bin_grid_count] == 0} {
        set bins [lindex $extra [incr i]]
        if {![string is integer -strict $bins] || $bins < 1} {
          error "GLOBAL_PLACE_ARGS -bin_grid_count must be a positive integer"
        }
      } elseif {[string match -ma* $arg] && [string first $arg -max_phi_coef] == 0} {
        set phi [lindex $extra [incr i]]
        if {![string is double -strict $phi] || !($phi > 0 && $phi < Inf)} {
          error "GLOBAL_PLACE_ARGS -max_phi_coef must be positive and finite"
        }
      } else {
        lappend args $arg
      }
    }
    if {$bins ne ""} { lappend args -bin_grid_count $bins }
    return [dict create bins $bins max_phi $phi extra_args $args]
  }

  # Resolve the same input during preflight and execution. Do not mask a
  # failed native run by quietly switching to an older checkpoint.
  proc seed_path {opt} {
    set dir [_get RESULTS_DIR]
    set stem [file join $dir [dict get $opt partition_input]]
    if {[file exists $stem.incomplete] || [file exists $stem.odb.stale]} {
      error "Need completed 2D partition input: $stem"
    }
    foreach path [list $stem.odb $stem.def] {
      if {![file exists $path]} { continue }
      if {![file isfile $path] || ![file size $path]} { error "Invalid 2D seed: $path" }
      return $path
    }
    # A portable floorplan or a 3D-Syn handoff may have no 2D placement.
    # Only those inputs may request initial coordinates from GPL.
    if {[dict get $opt partition_input] eq "2_3_physical_synth"
        && [file isfile [file join $dir 2_floorplan.def]]
        && (![file exists [file join $dir partition.txt]]
            || [file exists [file join $dir 2_2_floorplan_io.backend.odb]])} {
      return ""
    }
    error "Need placed 2D partition input: $stem.odb or $stem.def"
  }

  proc log_options {opt} {
    dict with opt {
      if {$max_phi eq ""} {
        set max_phi [expr {$penalty eq "auto" ? "auto" : "1.05"}]
      }
      puts "INFO(GP): timing_driven=$timing penalty=$penalty max_phi_coef=$max_phi iterations=$iterations padding=$padding partition_input=$partition_input extra_args={$extra_args}"
    }
  }
}
