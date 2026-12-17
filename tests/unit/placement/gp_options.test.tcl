# Exercise the database-free parser used by preflight and both GP passes.
set root [file normalize [file join [file dirname [info script]] .. .. ..]]
source $root/scripts_openroad/load.tcl
set ::env(REPORTS_DIR) .
source $root/scripts_openroad/util.tcl
source $root/scripts_openroad/gp_options.tcl
source $root/scripts_openroad/seed_penalty.tcl
proc check {cond} {
  if {![uplevel 1 [list expr $cond]]} { error "failed: $cond" }
}
proc options {args} {
  foreach key {PIN3D_GP_PENALTY PIN3D_GP_TIMING_DRIVEN OUTER_ITERATIONS GLOBAL_PLACE_ARGS
      INITIAL_PLACE_ARGS ORD_PARTITION_INPUT} {
    unset -nocomplain ::env($key)
  }
  set ::env(CELL_PAD_IN_SITES_GLOBAL_PLACEMENT) 0
  array set ::env $args
  return [::relative_gp::options]
}
set opt [options]
check {[dict get $opt timing] && [dict get $opt iterations] == 1}
check {[dict get $opt penalty] eq "auto" && [dict get $opt max_phi] eq ""}
check {[dict get $opt partition_input] eq "2_3_physical_synth"}
set extra {-overflow 0.12 -timing_driven_net_reweight_overflow {64 20}}
set opt [options PIN3D_GP_TIMING_DRIVEN 0 GLOBAL_PLACE_ARGS $extra OUTER_ITERATIONS 2]
check {![dict get $opt timing] && [dict get $opt iterations] == 2}
check {[dict get $opt extra_args] eq $extra}
foreach key {-timing_driven -timing_d -disable_timing_driven -keep_resize_below_overflow
    -keep_res -density -incremental -skip_initial_place -initial_place_max_iter
    -init_density_penalty -force_center_initial_place -skip_io -skip_nesterov_place
    -routability_driven -disable_routability_driven -pad_left -pad_right} {
  check {[catch {options GLOBAL_PLACE_ARGS [list $key 1]} msg] && [string match {*cannot override*} $msg]}
}
foreach value {0 7.99e-5 -1 NaN Inf wrong} {
  check {[catch {options PIN3D_GP_PENALTY $value}]}
}
foreach value {8e-5 0.1 1} {
  set opt [options PIN3D_GP_PENALTY $value]
  check {[::relative_gp::density_schedule bottom 0.5 $opt] eq [list $value 1.05]}
}
set opt [options PIN3D_GP_PENALTY 0.1 GLOBAL_PLACE_ARGS {
  -bin_grid_count 32 -bin 64 -max_phi_coef 1.06 -max_phi 1.12 -overflow 0.15}]
check {[dict get $opt bins] == 64}
check {[dict get $opt extra_args] eq {-overflow 0.15 -bin_grid_count 64}}
check {[::relative_gp::density_schedule upper 0.5 $opt] eq {0.1 1.12}}
foreach invalid {{-max_phi_coef} {-max_phi_coef NaN} {-max_phi_coef Inf} {-bin_grid_count}
                 {-bin_grid_count 0} {-bin 1.1}} {
  check {[catch {options GLOBAL_PLACE_ARGS $invalid}]}
}
check {[catch {options GLOBAL_PLACE_ARGS "\{"}]}
check {[catch {options PIN3D_GP_TIMING_DRIVEN flase}]}
check {[catch {options INITIAL_PLACE_ARGS {-overflow 0.1}}]}
check {[catch {options OUTER_ITERATIONS 0}]}
check {[catch {options CELL_PAD_IN_SITES_GLOBAL_PLACEMENT -1}]}
puts "PASS: GP options, reserved arguments, manual floor, grid and phi precedence"
