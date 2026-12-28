# ord-show-config reads the same environment and repair policy as the stages.
# Run under tclsh. Do not load a database, create run directories or call tools.
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
# Check only the stages being started. A standalone DesignOpt needs no GP seed.
if {$argv ne "" || [file tail $::env(CONFIG_FILE)] ne "config2d.mk"} {
  if {[catch {
    if {$argv ne "--check-global-place"} {
      source $::env(OPENROAD_SCRIPTS_DIR)/design_opt_options.tcl
      set design_opt [pin3d_design_opt_options]
    }
    if {$argv ne "--check-design-opt"} {
      source $::env(OPENROAD_SCRIPTS_DIR)/gp_options.tcl
      set gp [::relative_gp::options]
      if {$argv eq "--check-global-place"} {
        ::relative_gp::seed_path $gp
      }
    }
  } message]} {
    puts stderr "ERROR: $message"
    exit 1
  }
  if {$argv ne ""} { exit }
}

source $::env(UTILS_DIR)/tier_options.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_partition_helpers.tcl

source $::env(UTILS_DIR)/config_report.tcl

proc show_design_opt {options} {
  show_options {DesignOpt (pre-CTS)} {DESIGN_OPT_IMPROVE_ARGS DESIGN_OPT_DPL_ARGS}
  dict with options {
    if {!$skip_design} {
      show_effective_option DESIGN_OPT_REMOVE_BUFFERS $remove_buffers
      show_effective_option REPAIR_DESIGN_ARGS [_get REPAIR_DESIGN_ARGS <unset>]
      dict for {name setting} $margins {
        lassign $setting value key
        set source [setting_source $key]
        if {$name ne $key} { set source "$key from $source" }
        show_value $name $value $source
      }
    }
    if {!$skip_timing} {
      show_effective_option TNS_END_PERCENT [_get TNS_END_PERCENT]
      show_effective_option SKIP_GATE_CLONING [_get SKIP_GATE_CLONING]
      if {$setup_margin_pct eq ""} {
        show_effective_option SETUP_SLACK_MARGIN [_get SETUP_SLACK_MARGIN]
      } else {
        show_effective_option DESIGN_OPT_SETUP_MARGIN_PCT $setup_margin_pct
      }
      show_effective_option DESIGN_OPT_RECOVER_POWER $recover_power
      if {$recover_power > 0} {
        show_effective_option DESIGN_OPT_RECOVER_POWER_ITERS $recover_power_iters
        if {$post_setup_margin_pct ne ""} {
          show_effective_option DESIGN_OPT_POST_SETUP_MARGIN_PCT $post_setup_margin_pct
        }
      }
    }
  }
}

proc show_limit {name args} {
  foreach key [list $name {*}$args PIN3D_DPL_MAX_DISPLACEMENT] {
    if {[_get $key] ne ""} {
      set source $key
      if {$key eq $name} { set source [setting_source $key] }
      show_value $name [_get $key] $source
      return
    }
  }
  show_value $name <unset> {OpenROAD default}
}

proc show_skip {name {parent ""}} {
  global skipped
  set parent_skip [expr {$parent ne "" && $skipped($parent)}]
  lassign [resolve_repair_switch $name $parent_skip] value source
  set skipped($name) $value
  if {$source eq "parent"} {
    set source $parent
  } elseif {$source eq $name} {
    set source [setting_source $name]
  }
  show_value $name $value $source
}

proc show_repair {stage operations} {
  set name "SKIP_${stage}_REPAIR"
  show_skip $name
  foreach op $operations { show_skip "${name}_$op" $name }
}

puts "\n$::env(CONFIG_FILE)  |  $::env(PLATFORM)  |  $::env(DESIGN_NICKNAME)"
puts "Platform file  $::env(PLATFORM_DIR)/config.mk"
show_options {Technology and routing view} {
  USE_FLOW PROCESS TECH_LEF SC_LEF SET_RC_TCL MAKE_TRACKS FASTROUTE_TCL
  TAPCELL_TCL PDN_TCL MIN_ROUTING_LAYER MIN_CLK_ROUTING_LAYER MAX_ROUTING_LAYER
  RCX_RULES PIN3D_REQUIRE_RCX_LAYER_MATCH TIMING_DRIVEN_ROUTING
}
if {"-resistance_aware" in [global_route_args]} {
  puts "  GRT will use -resistance_aware for initial and incremental routing."
}
show_bond_options
show_options {Run and floorplan (CORE_UTILIZATION in percent)} {
  FLOW_VARIANT RESULTS_DIR NUM_CORES SKIP_STAGE_IMAGES
  CORE_UTILIZATION CORE_ASPECT_RATIO CORE_MARGIN PLACE_DENSITY PLACE_DENSITY_LB_ADDON
  PLACE_PINS_ARGS PIN3D_IO_FEEDBACK
}
if {[file tail $::env(CONFIG_FILE)] eq "config2d.mk"} {
  show_options {2D physical synthesis and partition} {
    SYNTH_HDL_FRONTEND SYNTH_HIERARCHICAL ABC_AREA SYNTH_ARGS SDC_FILE
    RESYNTH_AREA_RECOVER RESYNTH_TIMING_RECOVER TNS_END_PERCENT MAX_FANOUT_2D
    ORD_PARTITION_INPUT PIN3D_PARTITION_IO_POLICY PIN3D_PARTITION_ESTIMATE_RC
    PAR_SEED PAR_BAL_ITERATION TIER_PARTITION_ARGS
  }
  show_partition_sweep
  puts "\nRepair switches (1 skips, 0 follows stage policy)"
  show_repair FLOORPLAN {DESIGN TIMING}
  show_repair 2D_OPT {DESIGN TIMING TIE_FANOUT POST_DP}
} else {
  show_options {Macro placement, PDN and placement} {
    PIN3D_MACRO_PLACER MACRO_PLACE_HALO MACRO_PLACE_HALO_UPPER MACRO_PLACE_HALO_BOTTOM
    RTLMP_ARGS PDN_TCL_UPPER PDN_TCL_BOTTOM PDN_ARGS
    ORD_PARTITION_INPUT PIN3D_GP_TIMING_DRIVEN PIN3D_GP_PENALTY GLOBAL_PLACE_ARGS OUTER_ITERATIONS
    LEGALIZE_ARGS PIN3D_INACTIVE_TIER_DONT_TOUCH
  }
  ::relative_gp::log_options $gp
  show_tier_options
  show_design_opt $design_opt
  show_options {DesignOpt local trees} {
    PIN3D_LOCAL_TREE_ENABLE PIN3D_LOCAL_TREE_MIN_FANOUT PIN3D_LOCAL_TREE_BRANCH_FACTOR
    PIN3D_PORT_ROOT_MIN_FANOUT PIN3D_LOCAL_TREE_FANOUT_PER_DRIVE
  }
  show_effective_option PIN3D_PORT_TREE_ENABLE [dict get $design_opt port_trees]
  puts "\nDPL limits in microns (x y)"
  show_limit PIN3D_DPL_MAX_DISPLACEMENT
  show_limit PIN3D_DPL_MAX_DISPLACEMENT_UPPER
  show_limit PIN3D_DPL_MAX_DISPLACEMENT_BOTTOM
  show_limit PIN3D_CTS_DPL_MAX_DISPLACEMENT
  show_limit PIN3D_CTS_POST_DPL_MAX_DISPLACEMENT
  show_limit PIN3D_CTS_POST_TIMING_DPL_MAX_DISPLACEMENT PIN3D_CTS_POST_DPL_MAX_DISPLACEMENT
  show_limit PIN3D_POST_DESIGN_DPL_MAX_DISPLACEMENT
  show_limit PIN3D_POST_TIMING_DPL_MAX_DISPLACEMENT
  show_options {CTS, routing and extraction} {
    CTS_LAYER CTS_BUF_LIST CTS_ARGS CTS_DPL_ARGS CTS_POST_DPL_ARGS GLOBAL_ROUTE_ARGS
    DETAILED_ROUTE_END_ITERATION DETAILED_ROUTE_ARGS MAX_REPAIR_ANTENNAS_ITER_DRT RCX_ARGS
  }
  puts "\nRepair switches (1 skips, 0 follows stage policy)"
  show_repair DESIGN_OPT {DESIGN TIMING TIE_FANOUT}
  show_repair CTS_OWNER {CLOCK_INVERTERS CLOCK_NETS TIMING}
  show_repair CTS_POST {CLOCK_NETS TIMING}
  show_repair GRT {DESIGN TIMING}
  show_skip SKIP_GRT_REPAIR_SETUP SKIP_GRT_REPAIR_TIMING
  show_skip SKIP_GRT_REPAIR_HOLD SKIP_GRT_REPAIR_TIMING
  show_repair DRT {PDN_VIAS ANTENNAS}
  if {[_get CTS3D_SKIP_INCREMENTAL_REPAIR] ne ""} {
    show_options {Optional ord-route-3d-cts override} {CTS3D_SKIP_INCREMENTAL_REPAIR}
  }
}
