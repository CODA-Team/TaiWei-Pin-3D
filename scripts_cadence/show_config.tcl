# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# cds-show-config. Read the same Make exports as the requested phase.
# Does not initialize a database, check out licenses or create run folders.
source $::env(CADENCE_SCRIPTS_DIR)/utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_partition_helpers.tcl
source $::env(UTILS_DIR)/config_report.tcl

# Validate resolved Make values, including options set in a case config.
# All helpers below are Tcl-only. No Innovus database is required.
proc validate_cds_options {} {
  cds_process_node
  if {[_get CDS_RC_MODE] ni {lef qrc}} { error "CDS_RC_MODE must be lef or qrc" }
  if {![regexp {^[1-9][0-9]*$} [_get NUM_CORES]]} { error "NUM_CORES must be a positive integer" }
  set percent [_get CORE_UTILIZATION 60]
  if {![string is double -strict $percent] || !($percent > 0 && $percent <= 100)} {
    error "CORE_UTILIZATION must be greater than 0 and at most 100 percent"
  }
  cds_core_margins [_get CORE_MARGIN 0]
  foreach name {CDS_GENERATE_VIAS SKIP_STAGE_IMAGES TIMING_DRIVEN_ROUTING} { cds_boolean $name }
  if {[file tail $::env(CONFIG_FILE)] eq "config2d.mk"} {
    if {[_get GENUS_USE_SCAN_SEQS_FOR_NON_DFT] ne ""} {
      cds_boolean GENUS_USE_SCAN_SEQS_FOR_NON_DFT
    }
    set options {GENUS_GENERIC_ARGS GENUS_MAP_ARGS GENUS_OPT_ARGS
                 CDS_PREPLACE_FLOORPLAN_ARGS CDS_2D_OPT_ARGS CDS_2D_OPT_PLACE_ARGS}
  } else {
    cts_owner_tier
    cts_receive_roots
    if {![regexp {^[0-9]+$} [_get OUTER_ITERATIONS]]} {
      error "OUTER_ITERATIONS must be a non-negative integer"
    }
    if {[string tolower [_get CDS_FINAL_RC_MODE]] ni {native spef}} {
      error "CDS_FINAL_RC_MODE must be native or spef"
    }
    foreach name {PIN3D_INACTIVE_TIER_DONT_TOUCH
                  CDS_ROUTE_SI_DRIVEN CDS_ROUTE_USE_AUTO_VIA
                  CDS_SI_AWARE CDS_PIN_ACCESS_REROUTE_CLOCKS CDS_ROUTE_DRC_ECO} {
      cds_boolean $name
    }
    if {[cds_boolean CDS_PIN_ACCESS] && (![file isfile [_get CDS_PIN_ACCESS_PROFILE]] ||
        ![file readable [_get CDS_PIN_ACCESS_PROFILE]])} {
      error "CDS_PIN_ACCESS=1 requires a readable CDS_PIN_ACCESS_PROFILE: [_get CDS_PIN_ACCESS_PROFILE]"
    }
    foreach name {CDS_DESIGN_OPT_ARGS CDS_CTS_OWNER_OPT_ARGS CDS_CTS_RECEIVE_OPT_ARGS CDS_POSTROUTE_OPT_ARGS} { cds_opt_args $name }
    set options {CDS_FLOORPLAN_ARGS CDS_RDL_LAYERS CDS_MACRO_PLACE_ARGS CDS_PLACE_MODE_ARGS CDS_INITIAL_PLACE_ARGS
                 CDS_GLOBAL_PLACE_ARGS CDS_GLOBAL_PLACE_NO_REPAIR_ARGS
                 CDS_CTS_SPEC_ARGS CDS_CTS_ARGS
                 CDS_ROUTE_ARGS CDS_PIN_ACCESS_ROUTE_ARGS}
  }
  foreach name $options { cds_args $name }
}

proc show_cds_repairs {stage {operations {}}} {
  set parent "SKIP_CDS_${stage}_REPAIR"
  set disabled [cds_boolean $parent]
  set origin [setting_source $parent]
  # An explicit standalone tree build also disables the owner postCTS pass.
  if {$stage eq "CTS_OWNER" && !$disabled && "-cts" in [cds_args CDS_CTS_ARGS]} {
    set disabled 1
    set origin CDS_CTS_ARGS
  }
  show_value $parent $disabled $origin
  foreach op $operations {
    set key "${parent}_$op"
    set value [cds_boolean $key]
    if {$disabled} {
      show_value $key 1 $parent
    } else {
      show_value $key $value [setting_source $key]
    }
  }
}

source $::env(CADENCE_SCRIPTS_DIR)/cts_stage_common.tcl
validate_cds_options
puts "\n$::env(CONFIG_FILE)  |  $::env(PLATFORM)  |  $::env(DESIGN_NICKNAME)"
puts "Platform file  $::env(PLATFORM_DIR)/config.mk"
show_options {Cadence technology and execution} {
  USE_FLOW PROCESS CDS_PROCESS_NODE CDS_DRC_NODE CDS_RC_MODE CDS_GENERATE_VIAS QRC_FILE TECH_LEF SC_LEF
  FLOW_VARIANT RESULTS_DIR NUM_CORES SKIP_STAGE_IMAGES TIMING_DRIVEN_ROUTING
  CORE_UTILIZATION CORE_ASPECT_RATIO CORE_MARGIN
}
show_bond_options
if {[file tail $::env(CONFIG_FILE)] eq "config2d.mk"} {
  show_options {Genus and Innovus 2D physical synthesis} {
    SDC_FILE GENUS_GENERIC_ARGS GENUS_MAP_ARGS GENUS_OPT_ARGS
    GENUS_USE_SCAN_SEQS_FOR_NON_DFT
    GENUS_SYNTHESIS_TIMING_MARGIN_ENABLE GENUS_SETUP_UNCERTAINTY_RATIO
    GENUS_TNS_CRITICAL_RANGE_RATIO GENUS_SYNTHESIS_MAX_FANOUT
    CDS_PREPLACE_FLOORPLAN_ARGS CDS_2D_OPT_ARGS CDS_2D_OPT_PLACE_ARGS
  }
  show_cds_repairs 2D_OPT
  show_options {TritonPart on the Innovus preCTS netlist} {
    PIN3D_PARTITION_IO_POLICY PIN3D_PARTITION_ESTIMATE_RC
    PAR_SEED PAR_BAL_ITERATION TIER_PARTITION_ARGS
  }
  show_partition_sweep
} else {
  show_options {Floorplan, macros and PDN} {
    CDS_FLOORPLAN_ARGS CDS_RDL_LAYERS UPPER_SITE BOTTOM_SITE
    CDS_MACRO_PLACE_ARGS MACRO_PLACE_HALO_UPPER MACRO_PLACE_HALO_BOTTOM
    CDS_PDN_BOTTOM_TCL CDS_PDN_UPPER_TCL
  }
  show_options {Placement and DesignOpt} {
    CDS_TIER_FOOTPRINT_FILE CDS_BUF_FOOTPRINT_UPPER CDS_INV_FOOTPRINT_UPPER
    CDS_BUF_FOOTPRINT_BOTTOM CDS_INV_FOOTPRINT_BOTTOM CDS_PLACE_MODE_ARGS
    OUTER_ITERATIONS CDS_INITIAL_PLACE_ARGS CDS_GLOBAL_PLACE_ARGS
    CDS_GLOBAL_PLACE_NO_REPAIR_ARGS CDS_DESIGN_OPT_ARGS
    PIN3D_INACTIVE_TIER_DONT_TOUCH
  }
  source $::env(CADENCE_SCRIPTS_DIR)/tier_cell_policy.tcl
  source $::env(CADENCE_SCRIPTS_DIR)/tier_metrics.tcl
  show_tier_options
  show_effective_option PIN3D_METRIC_REPORT_MODE [_pin3d_metric_report_mode]
  show_options {CTS, routing and extraction} {
    CTS_LAYER CDS_CTS_RECEIVE_ROOTS CDS_CTS_SPEC_ARGS CDS_CTS_ARGS
    CDS_CTS_OWNER_OPT_ARGS CDS_CTS_RECEIVE_OPT_ARGS
    MIN_ROUTING_LAYER MAX_ROUTING_LAYER CDS_ROUTE_ARGS DETAILED_ROUTE_END_ITERATION
    CDS_ROUTE_SI_DRIVEN CDS_ROUTE_USE_AUTO_VIA CDS_PIN_ACCESS
    CDS_POSTROUTE_OPT_ARGS CDS_FINAL_RC_MODE CDS_SI_AWARE CDS_FINAL_SPEF
  }
  puts "  cds-restore uses native RC corners. CDS_FINAL_RC_MODE applies to cds-final."
  if {[_get CDS_PIN_ACCESS 0]} {
    show_options {Layer-Flip upper-tier access} {
      CDS_PIN_ACCESS_PROFILE CDS_PIN_ACCESS_REROUTE_CLOCKS CDS_PIN_ACCESS_ITERATIONS CDS_PIN_ACCESS_ROUTE_ARGS CDS_ROUTE_DRC_ECO
    }
  }
  puts "\nRepair switches (1 skips, 0 follows stage policy)"
  foreach stage {INITIAL_PLACE GLOBAL_PLACE} { show_cds_repairs $stage }
  show_cds_repairs DESIGN_OPT DESIGN
  show_cds_repairs CTS_OWNER POSTCTS
  foreach stage {CTS_RECEIVE ROUTE POSTROUTE} { show_cds_repairs $stage }
}
