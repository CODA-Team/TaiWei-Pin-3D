# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-2d-opt | 2D physical synthesis through preCTS, before partition.
# Input  2_2_floorplan_io.def/.v and the original 1_synth.sdc
# Output 2_3_physical_synth.def/.v, used by both partition and mapping
# ============================================================

# 1. Load the physical stage helpers.
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl

# 2. Stage inputs and outputs.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set REPORTS_DIR [_get REPORTS_DIR]
set DEF_IN      [file join $RESULTS_DIR 2_2_floorplan_io.def]
set V_IN        [file join $RESULTS_DIR 2_2_floorplan_io.v]
set SDC_IN      [file join $RESULTS_DIR 1_synth.sdc]
set DEF_OUT     [file join $RESULTS_DIR 2_3_physical_synth.def]
set V_OUT       [file join $RESULTS_DIR 2_3_physical_synth.v]
set ENC_OUT     [file join [_get OBJECTS_DIR] 2_3_physical_synth.enc]
set PNG_OUT     [file join $LOG_DIR 2_3_physical_synth.png]

# 3. Stage options. The two Innovus commands accept different arguments.
set skip_repair [cds_skip SKIP_CDS_2D_OPT_REPAIR]
set opt_args    [cds_args CDS_2D_OPT_ARGS]
set place_args  [cds_args CDS_2D_OPT_PLACE_ARGS]
if {$skip_repair && "-noPrePlaceOpt" ni $place_args} {
  lappend place_args -noPrePlaceOpt
}

# 4. Initialize the flat design from the IO checkpoint on every retry.
set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN

# 5. Configure the routing window, legalization gap and filler placement.
cds_apply_routing_layers
cds::log_cmd setPlaceMode -place_detail_legalization_inst_gap 1
cds::log_cmd setFillerMode -fitGap true

# 6. Run physical synthesis. Defer addTieHiLo to per-tier 3D placement.
set before [llength [dbGet -e top.insts]]
if {$skip_repair} {
  cds::log_cmd place_design {*}$place_args
} else {
  cds::log_cmd place_opt_design -out_dir $REPORTS_DIR -prefix physical_synth {*}$opt_args
}

# 7. Check placement and export the same design to partition (V) and mapping (DEF).
cds::log_cmd checkPlace
puts "INFO(CDS): preCTS instances before=$before after=[llength [dbGet -e top.insts]]"

cds::log_cmd defOut -netlist -floorplan $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
cds::log_cmd saveDesign $ENC_OUT
cds::require_outputs [list $DEF_OUT $V_OUT $ENC_OUT]
set PNG_OUT [cds_stage_image $PNG_OUT placement]

# Keep the preplace key for existing GUI sessions.
cds_write_stage_manifest $RESULTS_DIR preplace cds-2d-opt [dict create \
  def_in $DEF_IN v_in $V_IN sdc_in $SDC_IN def_out $DEF_OUT v_out $V_OUT \
  sdc_out $SDC_IN enc_out $ENC_OUT png_out $PNG_OUT]
puts "CDS_2D_OPT_COMPLETE"
exit
