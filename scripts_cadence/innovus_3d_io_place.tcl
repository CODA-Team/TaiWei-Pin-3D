# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# cds-3d-io | Place signal pins on the shared 3D perimeter.
# Input  2_3_floorplan_3d.def/.v, 1_synth.sdc
# Output 2_4_floorplan_io.def/.v
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
source $::env(CADENCE_SCRIPTS_DIR)/io_placement_utils.tcl

# 1. Load the unplaced floorplan and the original synthesis constraints.
set RESULTS_DIR [_get RESULTS_DIR]
set LOG_DIR     [_get LOG_DIR]
set DEF_IN      [file join $RESULTS_DIR 2_3_floorplan_3d.def]
set V_IN        [file join $RESULTS_DIR 2_3_floorplan_3d.v]
set SDC_IN      [file join $RESULTS_DIR 1_synth.sdc]
set DEF_OUT     [file join $RESULTS_DIR 2_4_floorplan_io.def]
set V_OUT       [file join $RESULTS_DIR 2_4_floorplan_io.v]
set PNG_OUT     [file join $LOG_DIR 2_4_floorplan_io.png]

set sdc $SDC_IN
source $::env(CADENCE_SCRIPTS_DIR)/mmmc_setup.tcl
cds_load_design $V_IN $SDC_IN $DEF_IN

# 2. Keep buses together and reserve 5% of the shorter edge at each corner.
# Assign one pin per edit, snap to tracks and legalize on the chosen layers.
set horizontal [_get IO_PLACER_H]
set vertical   [_get IO_PLACER_V]
set corner_fraction 0.05
set pin_plan [cds_io::perimeter_plan $horizontal $vertical $corner_fraction]
if {[llength $pin_plan]} {
  cds_io::with_pin_batch {
    foreach assignment $pin_plan {
      lassign $assignment pin side layer xy
      set quiet [expr {$side eq "LEFT" ? "-quiet" : ""}]
      cds::log_cmd editPin -pin $pin -layer $layer -side $side -assign $xy \
        -snap TRACK -fixOverlap 1 -skipWrappingPins -global_location {*}$quiet
    }
  }
  cds::log_cmd legalizePin -keepLayer -moveFixedPin
}

# 3. Upper macro placement reads this IO checkpoint directly.
cds::log_cmd defOut -floorplan $DEF_OUT
cds::log_cmd saveNetlist $V_OUT
cds::require_outputs [list $DEF_OUT $V_OUT]
set PNG_OUT [cds_stage_image $PNG_OUT io]
cds_write_stage_manifest $RESULTS_DIR io-place cds-3d-io [dict create \
  def_in $DEF_IN v_in $V_IN sdc_in $SDC_IN def_out $DEF_OUT v_out $V_OUT png_out $PNG_OUT]
exit
