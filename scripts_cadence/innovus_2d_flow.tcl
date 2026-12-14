# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-2d_flow | Standalone 2D comparison through routing and post-route ECO.
# Input  2_2_floorplan_io.def/.v, 1_synth.sdc
# Output 5_route.def/.v/.sdc and <design>_postRoute.enc[.dat]
# The 3D launcher uses cds-2d-opt and stops at preCTS for partitioning.
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/pdn_util.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tie_cells.tcl
source $::env(CADENCE_SCRIPTS_DIR)/route_options.tcl

# 1. Resolve the 2D checkpoint and repair options.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set REPORTS_DIR [_get REPORTS_DIR]
set OBJECTS_DIR [_get OBJECTS_DIR]
set DEF_IN      [file join $RESULTS_DIR 2_2_floorplan_io.def]
set V_IN        [file join $RESULTS_DIR 2_2_floorplan_io.v]
set SDC_IN      [file join $RESULTS_DIR 1_synth.sdc]
set DEF_OUT     [file join $RESULTS_DIR 5_route.def]
set V_OUT       [file join $RESULTS_DIR 5_route.v]
set SDC_OUT     [file join $RESULTS_DIR 5_route.sdc]
set ENC_OUT     [file join $OBJECTS_DIR ${DESIGN}_postRoute.enc]
set PNG_OUT     [file join $LOG_DIR 5_route.png]
set iterations  [_get DETAILED_ROUTE_END_ITERATION 20]
set route_timing [cds_boolean TIMING_DRIVEN_ROUTING 1]
set skip_place  [cds_skip SKIP_CDS_2D_OPT_REPAIR]
set skip_cts    [cds_skip SKIP_CDS_CTS_OWNER_REPAIR]
set skip_route  [cds_skip SKIP_CDS_POSTROUTE_REPAIR]
set opt_args    [cds_args CDS_2D_OPT_ARGS]
set place_args  [cds_args CDS_2D_OPT_PLACE_ARGS]
set cts_args    [cds_args CDS_CTS_ARGS]
if {$skip_place && "-noPrePlaceOpt" ni $place_args} { lappend place_args -noPrePlaceOpt }
if {$skip_cts && "-cts" ni $cts_args} { lappend cts_args -cts }

# 2. Keep the reference flow's single supply pair and OCV setup.
cds_require_files $DEF_IN $V_IN $SDC_IN
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds::log_cmd setMultiCpuUsage -localCpu [_get NUM_CORES 16]
set init_pwr_net VDD
set init_gnd_net VSS
set init_verilog $V_IN
set init_design_netlisttype Verilog
set init_design_settop 1
set init_top_cell $DESIGN
set init_lef_file $lefs
cds::log_cmd init_design -setup {WC_VIEW} -hold {BC_VIEW}
cds::log_cmd defIn $DEF_IN
cds::log_cmd set_power_analysis_mode -leakage_power_view WC_VIEW -dynamic_power_view WC_VIEW
cds::log_cmd set_interactive_constraint_modes {CON}
cds::log_cmd setAnalysisMode -reset
cds::log_cmd setAnalysisMode -analysisType onChipVariation -cppr both

# 3. Connect supplies and build the platform PDN before placement.
cds::log_cmd clearGlobalNets
cds::log_cmd globalNetConnect VDD -type pgpin -pin VDD -inst * -override
cds::log_cmd globalNetConnect VSS -type pgpin -pin VSS -inst * -override
cds::log_cmd globalNetConnect VDD -type tiehi -inst * -override
cds::log_cmd globalNetConnect VSS -type tielo -inst * -override
cds::log_cmd setOptMode -powerEffort low -leakageToDynamicRatio 0.5
cds::log_cmd setGenerateViaMode -auto true
cds::log_cmd generateVias
cds::log_cmd cds::build_2d_pdn $::env(PLATFORM_DIR)/util/pdn_config.tcl
cds_stage_image [file join $LOG_DIR 2_pdn.png] pdn

# 4. Both reference passes normally run placement and preCTS optimization.
file mkdir $REPORTS_DIR
cds_apply_routing_layers
foreach pass {prects legalize} {
  cds::log_cmd setPlaceMode -place_detail_legalization_inst_gap 1
  cds::log_cmd setFillerMode -fitGap true
  if {$skip_place} {
    cds::log_cmd place_design {*}$place_args
  } else {
    cds::log_cmd place_opt_design -out_dir $REPORTS_DIR -prefix $pass {*}$opt_args
    cds::log_cmd pc::repair_tie_cells $pass
  }
  cds::log_cmd checkPlace
  cds_stage_image [file join $LOG_DIR 3_$pass.png] placement
}

# 5. Build and propagate clocks on the same 2D database.
cds::log_cmd set_ccopt_property post_conditioning_enable_routing_eco 1
cds::log_cmd set_ccopt_property -cts_def_lock_clock_sinks_after_routing true
cds::log_cmd setOptMode -unfixClkInstForOpt false
cds::log_cmd create_ccopt_clock_tree_spec
# A live place_opt_design database requires the matching clock optimizer.
# Plain place_design and older Innovus releases use the CCOpt entry.
if {!$skip_place && [llength [info commands clock_opt_design]]} {
  cds::log_cmd clock_opt_design {*}$cts_args
} else {
  cds::log_cmd ccopt_design {*}$cts_args
}
route_propagate_clocks
cds_stage_image [file join $LOG_DIR 4_cts.png] clock

# 6. The 2D reference keeps auto-stop and checks placement during routing.
cds::log_cmd setNanoRouteMode -grouteExpWithTimingDriven false
cds::log_cmd setNanoRouteMode -drouteEndIteration $iterations
cds::log_cmd setNanoRouteMode -routeWithSiDriven true
cds::log_cmd setNanoRouteMode -routeWithTimingDriven [expr {$route_timing ? "true" : "false"}]
cds::log_cmd setNanoRouteMode -routeUseAutoVia true
cds::log_cmd setNanoRouteMode -routeWithViaInPin "1:1"
cds::log_cmd setNanoRouteMode -routeWithViaOnlyForStandardCellPin "1:1"
cds::log_cmd setNanoRouteMode -drouteOnGridOnly "via 1:1"
cds::log_cmd setNanoRouteMode -drouteAutoStop true
cds::log_cmd setNanoRouteMode -drouteExpAdvancedMarFix true
cds::log_cmd setNanoRouteMode -routeExpAdvancedTechnology true
cds::log_cmd routeDesign
if {!$skip_route} {
  cds_stage_image [file join $LOG_DIR 5_0_route.png] route
  cds::log_cmd optDesign -postRoute
}

# 7. Publish the routed design with this run's original 2D constraints.
cds::log_cmd defOut -netlist -floorplan -routing $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
cds::log_cmd saveDesign $ENC_OUT
file copy -force -- $SDC_IN $SDC_OUT
cds::require_outputs [list $DEF_OUT $V_OUT $SDC_OUT]
set PNG_OUT [cds_stage_image $PNG_OUT route]
puts "CDS_2D_COMPLETE 5_route"
exit
