# Run the GP stage with real option parsing, command logging and net locks.
set root [file normalize [file join [file dirname [info script]] .. .. ..]]
set scratch [exec mktemp -d]
unset ::env
set env(OPENROAD_SCRIPTS_DIR) $root/scripts_openroad
set env(RESULTS_DIR) $scratch
set env(REPORTS_DIR) $scratch
set env(CELL_PAD_IN_SITES_GLOBAL_PLACEMENT) 2
foreach f {load util placement_utils gp_options relative_gp seed_penalty} {
  source $env(OPENROAD_SCRIPTS_DIR)/$f.tcl
}
# Reuse the loaded helpers and stub only the database and stage I/O.
rename source run_script
proc source {path} {}
proc exit {} {}
namespace eval ord {}
namespace eval utl {}
foreach name {load_design utl::set_metrics_stage fastroute_setup pin3d_clear_macro_halos
              pin3d_metrics_invalidate_cache write_db write_def write_verilog} {
  proc $name {args} {}
}
proc _pin3d_metric_report_mode {} { return off }
proc report_placement_metrics {stage point} { lappend ::events $point }
proc pin3d_save_tier_image {path kind tier} { lappend ::events image-$tier }
proc pin3d_record_stage {args} { lappend ::events publish }
proc ::relative_gp::seed {block path} { lappend ::events seed }
proc pin3d_with_tier_view {tier body} { uplevel 1 $body }
proc apply_tier_policy {tier args} {
  check {$args eq {-fixlib 1 -netlist_mask 0 -rebuild_rows 1}}
  set ::active $tier
}
# One full-core cell gives each tier a different excess over its target.
proc calculate_placement_density {} { return [dict get {upper 0.5 bottom 0.75} $::active] }
proc ::relative_gp::tier_geometry {block padding} { return {{{0 0 10 10}} {} 100} }
proc core {method} { return [dict get {xMin 0 yMin 0 xMax 10 yMax 10} $method] }
proc ord::get_db_block {} { return block }
proc block {method} {
  return [dict get {getInsts cell getNets {locked free} getCoreArea core} $method]
}
proc net {id method args} {
  if {$method eq "isDoNotTouch"} { return $::locks($id) }
  if {$method ne "setDoNotTouch" || $id eq "locked"} { error "unexpected net edit" }
  set ::locks($id) [lindex $args 0]
}
foreach id {locked free} { interp alias {} $id {} net $id }
array set locks {locked 1 free 0}
proc global_placement {args} {
  lappend ::calls [list $::active $::locks(free) $args]
  if {$::fail} { error "GPL failed" }
}
proc check {cond} {
  if {![uplevel 1 [list expr $cond]]} { error "failed: $cond" }
}
proc run_gp {{fail 0}} {
  set ::calls {}
  set ::events {}
  set ::fail $fail
  uplevel #0 [list run_script $::env(OPENROAD_SCRIPTS_DIR)/global_place_3d.tcl]
}

try {
  close [open $scratch/2_floorplan.def w]
  close [open $scratch/2_floorplan.sdc w]
  # Standalone initialization is untimed. Only the two main passes lock nets.
  run_gp
  check {[lindex $calls 0] eq {upper 0 {-skip_nesterov_place -density 0.5}}}
  check {[lindex $calls 1] eq {bottom 0 {-skip_nesterov_place -density 0.75}}}
  set common {-pad_left 2 -pad_right 2 -routability_driven -skip_initial_place}
  set timed {-timing_driven -keep_resize_below_overflow 0 -max_phi_coef 1.05}
  set upper [list -density 0.5 -init_density_penalty 0.125 {*}$common {*}$timed]
  set bottom [list -density 0.75 -init_density_penalty 0.05 {*}$common {*}$timed]
  check {[lrange $calls 2 end] eq [list [list upper 1 $upper] [list bottom 1 $bottom]]}
  check {$locks(locked) && !$locks(free)}
  check {$events eq {image-upper image-bottom after publish}}

  # A seeded run must release locks and stop publishing if GPL throws.
  set out [open $scratch/2_3_physical_synth.odb w]
  puts $out mock
  close $out
  check {[catch {run_gp 1} msg] && $msg eq "GPL failed"}
  check {$locks(locked) && !$locks(free) && $events eq {seed}}

  # Native list values, grid and growth cap must survive two rounds exactly once.
  set env(PIN3D_GP_TIMING_DRIVEN) 0
  set env(PIN3D_GP_PENALTY) 0.1
  set env(OUTER_ITERATIONS) 2
  set env(GLOBAL_PLACE_ARGS) {-bin 32 -max_phi 1.12 -timing_driven_net_reweight_overflow {64 20}}
  run_gp
  set extra {-timing_driven_net_reweight_overflow {64 20} -bin_grid_count 32 -max_phi_coef 1.12}
  set upper [list -density 0.5 -init_density_penalty 0.1 {*}$common {*}$extra]
  set bottom [list -density 0.75 -init_density_penalty 0.1 {*}$common {*}$extra]
  set round [list [list upper 0 $upper] [list bottom 0 $bottom]]
  check {$calls eq [concat $round $round]}
  check {$events eq {seed image-upper image-bottom image-upper image-bottom after publish}}
  puts "PASS: GP initialization, tier commands, timing guards, failure and checkpoint order"
} finally {
  file delete -force -- $scratch
}
