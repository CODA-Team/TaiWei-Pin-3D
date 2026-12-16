# ============================================================
# io_place_3d.tcl  (ord-3d-io)
# Place signal ports on their partition-assigned die, bottom then upper.
# Input:  2_3_floorplan_3d.def/.sdc, partition.txt.
# PIN3D_IO_FEEDBACK=1 also reads io_feedback_assignment.list from ord-io.
# Output: 2_4_floorplan_io.def/.v/.sdc and a verified two-die IO listing.
# ============================================================

source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/io_place_helpers.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/partition_io.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/io_place_3d_helpers.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl

# 1. Define the stage files and tier-specific metal layers.
set LOG_DIR      [_get LOG_DIR]
set RESULTS_DIR  [_get RESULTS_DIR]
set IMAGES_DIR   [file join [_get REPORTS_DIR] images]
set DEF_IN       [file join $RESULTS_DIR 2_3_floorplan_3d.def]
set SDC_IN       [pin3d_checkpoint_sdc $DEF_IN]
set PARTITION_IN [file join $RESULTS_DIR partition.txt]
set FEEDBACK_IN  [file join $RESULTS_DIR io_feedback_assignment.list]
set AUDIT_OUT    [file join $LOG_DIR io_feedback_mapping.rpt]
set DEF_OUT      [file join $RESULTS_DIR 2_4_floorplan_io.def]
set V_OUT        [file join $RESULTS_DIR 2_4_floorplan_io.v]
set feedback     [_pin3d_boolean_env PIN3D_IO_FEEDBACK 0]
set min_tracks   2
set layers(bottom) [list $::env(IO_PLACER_H_BOTTOM) $::env(IO_PLACER_V_BOTTOM)]
set layers(upper)  [list $::env(IO_PLACER_H_UPPER) $::env(IO_PLACER_V_UPPER)]

# 2. Resolve the partition orientation from the mapped masters.
load_design $DEF_IN $SDC_IN "3D IO placement"
set ports [io_signal_ports]
set partition [::pin3d_io::partition_ports $PARTITION_IN $ports]
log_cmd clear_io_pin_constraints
if {$feedback} {
  source $::env(OPENROAD_SCRIPTS_DIR)/io_feedback.tcl
  set records [::pin3d_io_feedback::read_assignment $FEEDBACK_IN $ports]
  set audit [open $AUDIT_OUT w]
  puts $audit "# pin tier side source_fraction assigned_um actual_x_um actual_y_um layer"
} else {
  file delete -- $AUDIT_OUT
  # Use the larger corner clearance on both dies, as in the original PPL flow.
  set margin [expr {max([io_corner_margin {*}$layers(bottom) $min_tracks],
                        [io_corner_margin {*}$layers(upper) $min_tracks])}]
}

# 3. Run either native PPL or the placement-informed assignment on each die.
try {
  foreach tier {bottom upper} {
    set pins [dict get $partition ${tier}_pins]
    if {$feedback} {
      ::pin3d_io_feedback::place_tier $tier $pins {*}$layers($tier) $records $audit
    } else {
      io_report_capacity $tier $pins {*}$layers($tier) $margin $min_tracks
      ::pin3d_io::place_subset $tier $pins {*}$layers($tier) $margin $min_tracks
    }
    pin3d_save_stage_image [file join $IMAGES_DIR "2_4_floorplan_io_${tier}.webp"] io $tier
  }
} finally {
  if {$feedback} { close $audit }
}
if {!$feedback} { ::pin3d_io::set_pin_status $ports PLACED }

# 4. Check all pins and publish one full-stack checkpoint.
::pin3d_io::verify_and_report $partition $layers(upper) $layers(bottom) \
  [file join $LOG_DIR io_pin_tiers.rpt]
::pin3d_io::write_placed_pins [file join $LOG_DIR io_pin_placement.txt] $ports
report_floorplan_metrics 2_4_floorplan_io
pin3d_save_stage_image [file join $IMAGES_DIR 2_4_floorplan_io.webp] io
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
file copy -force $SDC_IN [file rootname $DEF_OUT].sdc
exit
