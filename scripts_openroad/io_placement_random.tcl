# 2D IO and coarse global placement (ord-io).
# Input:  2_1_floorplan.odb and 1_synth.sdc.
# Output: 2_2_floorplan_io.odb/.def/.v, plus optional IO feedback.
# PIN3D_IO_FEEDBACK=1 adds one placement-informed IO/placement iteration and
# exports a normalized boundary assignment for the later 3D IO stage.

source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl

# 1. Define the unoptimized 2D checkpoint and optional boundary handoff.
set RESULTS_DIR  [_get RESULTS_DIR]
set ODB_IN       [file join $RESULTS_DIR 2_1_floorplan.odb]
set SDC_IN       [file join $RESULTS_DIR 1_synth.sdc]
set ODB_OUT      [file join $RESULTS_DIR 2_2_floorplan_io.odb]
set DEF_OUT      [file join $RESULTS_DIR 2_2_floorplan_io.def]
set V_OUT        [file join $RESULTS_DIR 2_2_floorplan_io.v]
set FEEDBACK_OUT [file join $RESULTS_DIR io_feedback_assignment.list]
set feedback     [_pin3d_boolean_env PIN3D_IO_FEEDBACK 0]
set padding      [_get CELL_PAD_IN_SITES_GLOBAL_PLACEMENT]

# 2. Place pins, then compute coarse cell locations.
load_design $ODB_IN $SDC_IN "2D IO placement"
source $::env(OPENROAD_SCRIPTS_DIR)/io_place.tcl
set place_density [calculate_placement_density]
log_cmd global_placement -density $place_density -pad_left $padding -pad_right $padding

# 3. Optionally refine IO once using the placed cells and export normalized
#    edge coordinates for 3D IO. Do not reuse a previous assignment on retry.
file delete -- $FEEDBACK_OUT
if {$feedback} {
  source $::env(OPENROAD_SCRIPTS_DIR)/io_feedback.tcl
  source $::env(OPENROAD_SCRIPTS_DIR)/io_place.tcl
  log_cmd global_placement -density $place_density -skip_initial_place \
    -pad_left $padding -pad_right $padding
  log_cmd estimate_parasitics -placement
  ::pin3d_io_feedback::write_assignment $FEEDBACK_OUT
}

# 4. Keep these files intact when rerunning ord-2d-opt.
log_cmd write_db $ODB_OUT
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
exit
