# Run with tclsh. No OpenROAD database or PDK is required.
set root [file normalize [file join [file dirname [info script]] .. .. ..]]
source $root/scripts_openroad/seed_penalty.tcl
source $root/scripts_openroad/relative_gp.tcl
proc check {x} {if {![uplevel 1 [list expr $x]]} {error "failed $x"}}
set last 0
for {set i 0} {$i<=1000} {incr i} {
 set f [::relative_gp::penalty_from_excess [expr {$i/1000.0}] [expr {$i/1000.0}]]
 check {$f>=$last && $f>=0.05 && $f<=0.5};set last $f
}
check {[::relative_gp::penalty_from_excess 0.5 0.5]==0.25}
foreach x {NaN -0.1 1.1 foo} {check {[catch {::relative_gp::penalty_from_excess $x 0}]}}
check {[::relative_gp::overflow {0 0 10 10} {{0 0 10 10}} {} 0.5 2 2]==0.5}
check {[::relative_gp::overflow {0 0 10 10} {{0 0 10 10}} {{0 0 5 10}} 0.5 2 2]==0.75}
check {[::relative_gp::overflow {0 0 10 10} {} {} 0.5 2 2]==0.0}
check {[::relative_gp::grid 1000 1000 1000 250000 .5 32] eq {32 32}}
check {[::relative_gp::grid 1000 1000 1000 250000 .5 ""] eq {32 32}}
check {[::relative_gp::growth_limit 1 1]==1.05}
check {[::relative_gp::growth_limit 0.05 1]==1.20}
check {abs(pow([::relative_gp::growth_limit 0.25 1],12)*0.25-1)<1e-10}
foreach x {NaN -1 0 Inf not_a_number} {check {[catch {::relative_gp::growth_limit $x 1}]}}
puts "PASS: bounds, monotonicity, obstacles and area"
check {[::relative_gp::overflow {0 0 10 10} {{0 0 5 5} {0 0 5 5}} {} 1.0 2 2 0]==0.5}
check {[::relative_gp::overflow {0 0 10 10} {{0 0 5 5}} {{0 0 5 5}} 1.0 2 2 0]==1.0}
check {[::relative_gp::overflow {0 0 10 10} {{0 0 5 5}} {{5 0 10 5}} 1.0 2 2 0]==0.0}
puts "PASS: raw movable area and fixed capacity"

check {[::relative_gp::headroom {0 0 10 10} {{-5 -5 3 12} {8 0 12 10}} 20 0.5] > 0.1999}
check {[::relative_gp::headroom {0 0 10 10} {{-5 -5 3 12} {8 0 12 10}} 20 0.5] < 0.2001}
check {[::relative_gp::headroom {0 0 10 10} {} 50 0.4] == 0}
check {[::relative_gp::growth_limit 0.05 0] == 1.05}
check {[::relative_gp::growth_limit 0.15 0.2] < [::relative_gp::growth_limit 0.15 0.9]}
check {[::relative_gp::penalty_from_excess 0.5 0.1] < [::relative_gp::penalty_from_excess 0.5 0.3]}
puts "PASS: capacity, clipped halo, phi limit"

proc block {method} {return {locked free}}
proc net {id method args} {
  if {$method eq "isDoNotTouch"} {return $::locks($id)}
  if {$method ne "setDoNotTouch"} {error "unexpected net method"}
  if {$id eq "locked"} {error "caller lock must remain untouched"}
  set ::locks($id) [lindex $args 0]
}
foreach id {locked free} {interp alias {} $id {} net $id}
array set locks {locked 1 free 0}
proc fake_gpl {fail} {
  check {$::locks(locked) && $::locks(free)}
  if {$fail} {error "test failure"}
  return ok
}
check {[::relative_gp::with_timing_net_locks block {fake_gpl 0}] eq "ok"}
check {$locks(locked) && !$locks(free)}
check {[catch {::relative_gp::with_timing_net_locks block {fake_gpl 1}} msg] && $msg eq "test failure"}
check {$locks(locked) && !$locks(free)}
puts "PASS: net lock restoration on success and error"
