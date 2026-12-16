# ============================================================
# floorplan_3d.tcl  (ord-3d-floorplan)
# Build a new 3D outline from the mapped netlist, without 2D coordinates.
# Input:  <design>_3D.fp.v and 1_synth.sdc.
# Output: 2_3_floorplan_3d.def/.v/.sdc.
# ============================================================

source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/floorplan_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl

# 1. Define the checkpoint and outline options.
set RESULTS_DIR [_get RESULTS_DIR]
set V_IN        [file join $RESULTS_DIR "$::env(DESIGN_NAME)_3D.fp.v"]
set SDC_IN      [file join $RESULTS_DIR 1_synth.sdc]
set DEF_OUT     [file join $RESULTS_DIR 2_3_floorplan_3d.def]
set V_OUT       [file join $RESULTS_DIR 2_3_floorplan_3d.v]
set IMAGE_OUT   [file join [_get REPORTS_DIR] images 2_3_floorplan_3d.webp]

set utilization [_get CORE_UTILIZATION 60]
set aspect [_get CORE_ASPECT_RATIO [_get ASPECT_RATIO 1.0]]
lassign [pin3d_core_margins] left bottom right top
if {$utilization <= 0 || $utilization > 100} { error "CORE_UTILIZATION must be in (0,100]" }
if {$aspect <= 0} { error "CORE_ASPECT_RATIO (height/width) must be positive" }
set site_args {}
append_env_var site_args PLACE_SITE -site 1

# 2. Size both dies for the larger of the two mapped cell areas.
load_design $V_IN $SDC_IN "3D floorplan"
set block [ord::get_db_block]
foreach grid [$block getTrackGrids] { odb::dbTrackGrid_destroy $grid }
lassign [get_tier_areas_um2] upper_area bottom_area upper_count bottom_count method
set limiting_area [expr {max($upper_area, $bottom_area)}]
puts "INFO: tier areas in um^2 ($method) upper=$upper_area ($upper_count) bottom=$bottom_area ($bottom_count)"
if {$limiting_area > 0} {
  set core_area [expr {$limiting_area / (double($utilization) / 100.0)}]
  set width [expr {sqrt($core_area / $aspect)}]
  set height [expr {$width * $aspect}]
  set core [list $left $bottom [expr {$left+$width}] [expr {$bottom+$height}]]
  set die [list 0 0 [expr {$width+$left+$right}] [expr {$height+$bottom+$top}]]
  log_cmd initialize_floorplan -die_area $die -core_area $core {*}$site_args
} else {
  puts stderr "WARNING: No tier areas available, falling back to total utilization"
  log_cmd initialize_floorplan -utilization $utilization -aspect_ratio $aspect \
    -core_space [list $bottom $top $left $right] {*}$site_args
}

# 3. Install the platform tracks and publish the outline.
if {[env_var_exists_and_non_empty MAKE_TRACKS]} {
  log_cmd source $::env(MAKE_TRACKS)
} else {
  log_cmd make_tracks
}
report_floorplan_metrics 2_3_floorplan_3d
pin3d_save_stage_image $IMAGE_OUT floorplan
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
file copy -force $SDC_IN [file rootname $DEF_OUT].sdc
exit
