# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# cds-3dsyn-handoff | Prepare the 3D-Syn backend partition input.
# Input  base.v, 1_synth.sdc
# Output 2_2_floorplan_io.backend.def/.v and a native preplace database
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl

# 1. The coarse netlist and 3D-Syn result names differ from cds-2d-opt.
set RESULTS_DIR [_get RESULTS_DIR]
set STAGE_DIR   [_get SYN3D_HANDOFF_DIR]
set LOG_DIR     [file join [_get LOG_DIR] 3dsyn handoff]
set V_IN        [file join $RESULTS_DIR base.v]
set SDC_IN      [file join $RESULTS_DIR 1_synth.sdc]
set DEF_OUT     [file join $RESULTS_DIR 2_2_floorplan_io.backend.def]
set V_OUT       [file join $RESULTS_DIR 2_2_floorplan_io.backend.v]
set ENC_OUT     [file join $STAGE_DIR 2_2_floorplan_io.backend.enc]
set PNG_OUT     [file join $LOG_DIR 01_backend_preplace.png]
set MANIFEST    [file join $STAGE_DIR backend_preplace.tcl]
set enable_opt  [cds_boolean SYN3D_BACKEND_PREPLACE_OPT 1]
file mkdir $RESULTS_DIR $STAGE_DIR $LOG_DIR
cds_require_files $V_IN $SDC_IN

# 2. Retain 3D-Syn's analysis and via generation settings.
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
set init_verilog $V_IN
set init_design_netlisttype Verilog
set init_design_settop 1
set init_top_cell $DESIGN
set init_lef_file $lefs

cds::log_cmd setGenerateViaMode -auto true
cds::log_cmd init_design -setup {WC_VIEW} -hold {BC_VIEW}
cds::log_cmd set_power_analysis_mode -leakage_power_view WC_VIEW -dynamic_power_view WC_VIEW
cds::log_cmd set_interactive_constraint_modes {CON}
cds::log_cmd setAnalysisMode -reset
cds::log_cmd setAnalysisMode -analysisType onChipVariation -cppr both
cds::log_cmd setOptMode -powerEffort low -leakageToDynamicRatio 0.5
cds::log_cmd setGenerateViaMode -auto true
cds::log_cmd generateVias
cds::log_cmd createBasicPathGroups -expanded

# 3. Place the perimeter pins with the original 3D-Syn helper.
set core_util [_get CORE_UTILIZATION 60]
set aspect_ratio [_get CORE_ASPECT_RATIO 1.0]
set core_margin [_get CORE_MARGIN 0]
set util [expr {double($core_util) / 100.0}]
cds::log_cmd floorPlan -r $aspect_ratio $util $core_margin $core_margin $core_margin $core_margin
cds::log_cmd generateTracks
source $::env(CADENCE_SCRIPTS_DIR)/place_pin.tcl

# 4. Keep this adapter's pin assignment and optional placement optimization.
set place_args {}
if {!$enable_opt} { lappend place_args -noPrePlaceOpt }
cds::log_cmd place_design {*}$place_args

# 5. The partition step consumes the DEF and the netlist. Keep the input SDC.
cds::log_cmd defOut -floorplan $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
cds::log_cmd saveDesign $ENC_OUT
cds::require_outputs [list $DEF_OUT $V_OUT]
set image [cds_stage_image $PNG_OUT placement]
cds_write_manifest_file $MANIFEST 3dsyn-backend-preplace cds-3dsyn-handoff [dict create \
  v_in $V_IN sdc_in $SDC_IN def_out $DEF_OUT v_out $V_OUT sdc_out $SDC_IN \
  enc_out $ENC_OUT png_out $image backend_preplace_optimization $enable_opt]
exit
