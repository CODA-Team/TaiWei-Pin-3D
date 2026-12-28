# Exercise the real SDC trace and post-placement ordering without OpenROAD.
set root [file normalize [file join [file dirname [info script]] .. .. ..]]
source $root/scripts_openroad/physical_synth_utils.tcl
proc check {condition} {
  if {![uplevel 1 [list expr $condition]]} { error "failed: $condition" }
}
proc current_design {} { return top }
proc get_name {cell} { return [lindex [split $cell :] 1] }
namespace eval sta {
  proc set_cell_fanout_limit {cell kind value} {
    if {$value == 7} { error "rejected constraint" }
    set ::limits([get_name $cell],$kind) $value
  }
  proc set_port_fanout_limit {port kind value} { set ::limits($port,$kind) $value }
}
proc set_max_fanout {value cell} { sta::set_cell_fanout_limit cell:$cell max $value }
proc load_design {def sdc label} {
  check {$def eq "io.def" && $sdc eq "synth.sdc" && $label eq "2D physical synthesis"}
  array unset ::limits
  foreach value $::sdc_values { set_max_fanout $value [current_design] }
  # A failed setter caught by the SDC must not supersede its last valid limit.
  catch {set_max_fanout 7 [current_design]}
  sta::set_cell_fanout_limit cell:child max 3
  sta::set_cell_fanout_limit cell:top min 2
  sta::set_port_fanout_limit data max 5
  if {$::fail_load} { error "injected load error" }
}
proc log_cmd {cmd args} { lappend ::events [list $cmd {*}$args] }

set fail_load 0
foreach {sdc_values requested expected} {
  {}     32 32
  16     32 16
  64     32 32
  {8 24} 32 24
  96     64 64
  16      0 16
  {}      0 {}
} {
  tech_opt_load_design io.def synth.sdc $requested
  if {$expected eq ""} {
    check {![info exists limits(top,max)]}
  } else {
    check {$limits(top,max) == $expected}
  }
  check {$limits(data,max) == 5 && $limits(child,max) == 3 && $limits(top,min) == 2}
  check {![llength [trace info execution ::sta::set_cell_fanout_limit]]}
}
set fail_load 1
check {[catch {tech_opt_load_design io.def synth.sdc 32} msg] && $msg eq "injected load error"}
check {![llength [trace info execution ::sta::set_cell_fanout_limit]]}
set fail_load 0
foreach limit {-1 1.5 bad} {
  check {[catch {tech_opt_load_design io.def synth.sdc $limit} msg] && [string match *MAX_FANOUT_2D* $msg]}
}

proc repair_design_helper {} { lappend ::events design }
proc repair_timing_helper {} { lappend ::events timing }
foreach {skip_design skip_timing expected} {
  0 0 {{estimate_parasitics -placement} design {estimate_parasitics -placement} timing}
  1 0 {{estimate_parasitics -placement} timing}
  0 1 {{estimate_parasitics -placement} design}
  1 1 {}
} {
  set events {}
  tech_opt_post_dp_repair $skip_design $skip_timing
  check {$events eq $expected}
}
