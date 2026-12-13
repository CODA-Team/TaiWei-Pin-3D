# Print effective options for ord-show-config and cds-show-config.
# Both callers provide _get and the same TritonPart validation functions.
proc setting_source {name} {
  foreach {keys label} {
    CONFIG_COMMAND_KEYS  {command line}
    CONFIG_ENV_KEYS      environment
    CONFIG_DESIGN_KEYS   design
    CONFIG_PLATFORM_KEYS platform
  } {
    if {$name in [split [_get $keys]]} { return $label }
  }
  return Makefile
}

proc show_value {name value source} {
  puts [format "  %-42s %s  (%s)" $name $value $source]
}

# Show the value the stage will use even if it comes from a Tcl default.
proc show_effective_option {key value} {
  set source [setting_source $key]
  if {[_get $key] eq ""} { set source "stage default" }
  show_value $key $value $source
}

proc show_tier_options {} {
  # Validate overrides even when the master switch forces all nets.
  pin3d_requested_allow_net upper
  show_effective_option PIN3D_ALLOW_NET_FLOW [pin3d_allow_net_flow_mode]
  if {![pin3d_allow_net_flow_enabled]} {
    show_value TIER_ALLOW_NET all PIN3D_ALLOW_NET_FLOW
  } elseif {[_get TIER_ALLOW_NET] eq "" && [_get ALLOW_NET] ne ""} {
    show_value TIER_ALLOW_NET [_get ALLOW_NET] ALLOW_NET
  } else {
    show_effective_option TIER_ALLOW_NET [_get TIER_ALLOW_NET {active tier}]
  }
}

proc show_options {title names} {
  puts "\n$title"
  foreach name $names {
    set value [_get $name]
    set source [setting_source $name]
    if {$name eq "GLOBAL_ROUTE_ARGS" && [_get CONFIG_GRID_FROM_PLATFORM 0]} {
      append source " + platform grid"
    }
    if {$value eq ""} {
      set source "stage default"
      set value <unset>
      switch -- $name {
        PIN3D_MACRO_PLACER { set value rtlmp }
        PAR_SEED { set value 1 }
        MACRO_PLACE_HALO_UPPER - MACRO_PLACE_HALO_BOTTOM {
          set value [_get MACRO_PLACE_HALO {0 0}]
          if {[_get MACRO_PLACE_HALO] ne ""} { set source MACRO_PLACE_HALO }
        }
        MAX_REPAIR_ANTENNAS_ITER_DRT { set value 0 }
      }
    }
    show_value $name $value $source
  }
}

proc show_bond_options {} {
  show_options {Hybrid bonding (destination stack, dimensions in microns)} {
    PARTITION_TECH_FILE HB_CUT_LAYER HB_LAYER_WIDTH_UM HB_LAYER_SPACING_UM
    HB_VIA_DENSITY CUTS_PER_NET CUT_TOL
  }
  show_value HB_PITCH_UM [dict get [partition_hb_geometry] hb_pitch_um] {width + spacing}
}

proc show_partition_sweep {} {
  set points [partition_integer PAR_BAL_ITERATION 11 2]
  set plan [partition_job_plan $points]
  show_options {Partition queue} {PAR_JOBS}
  puts [format {  %d points, one solve per point, seed %d, %d OpenROAD process(es), %d thread(s) each} \
    $points [partition_seed] [dict get $plan jobs] [dict get $plan threads_per_job]]
  if {[_get PAR_SCALE_FACTOR] eq ""} {
    show_options {UB sweep (50/50 split)} {PAR_BAL_LO PAR_BAL_HI PIN_PARTITION_MODE_B}
  } else {
    show_options {BB sweep (target split plus delta on tier 0)} {
      PAR_SCALE_FACTOR PAR_BB_DELTA_LO PAR_BB_DELTA_HI PAR_BB_UB
    }
  }
  partition_validate_solver_args [_get TIER_PARTITION_ARGS]
}
