# One OpenROAD process owns both the unsplit CTS timing graph and the
# F3DGR timing callback. The two physical DEFs are written later by Pin3D.
if {![llength [info commands pin3d_joint_route]]} {
  error "The joint backend requires an OpenROAD build with pin3d_joint_route"
}
foreach key {PIN3D_JOINT_DEF PIN3D_JOINT_SDC PIN3D_JOINT_LEFS PIN3D_JOINT_INPUT
             PIN3D_JOINT_OUTPUT PIN3D_JOINT_FLUTE PIN3D_JOINT_THREADS
             OPENROAD_SCRIPTS_DIR PLATFORM_DIR SET_RC_TCL} {
  if {![info exists ::env($key)] || $::env($key) eq ""} {
    error "Missing joint STA input $key"
  }
}
source [file join $::env(OPENROAD_SCRIPTS_DIR) load.tcl]
# Use exactly the LEFs used to export the routing problem, including macros.
set ::env(LEF_FILES) $::env(PIN3D_JOINT_LEFS)
load_design $::env(PIN3D_JOINT_DEF) $::env(PIN3D_JOINT_SDC) "Load full-stack CTS for F3DGR"
set clocks [all_clocks]
if {![llength $clocks]} { error "No clocks in the full-stack joint STA constraints" }
set_propagated_clock $clocks
estimate_parasitics -placement

# Raw STA accessors return seconds even when the two platforms use different
# Liberty time units. Keep positive worst slack distinct from zero WNS.
proc pin3d_joint_sta_report {stage} {
  if {[sta::worst_slack_vertex max] in {NULL ""}} {
    error "No constrained setup endpoint for joint timing at $stage"
  }
  puts "PIN3D_JOINT_STA stage=$stage clocks=[llength [all_clocks]] endpoints=[sta::endpoint_count]"
  foreach mode {max min} check {setup hold} {
    if {[sta::worst_slack_vertex $mode] in {NULL ""}} {
      puts "PIN3D_JOINT_SLACK stage=$stage check=$check unconstrained=1"
      continue
    }
    set slack [expr {[sta::worst_slack_cmd $mode] * 1.0e12}]
    set tns [expr {[sta::total_negative_slack_cmd $mode] * 1.0e12}]
    puts [format {PIN3D_JOINT_SLACK stage=%s check=%s worst_ps=%.6f wns_ps=%.6f tns_ps=%.6f violations=%d} \
      $stage $check $slack [expr {min(0.0,$slack)}] $tns [sta::endpoint_violation_count $mode]]
  }
}
pin3d_joint_sta_report placement
set repair_dir ""
if {[info exists ::env(PIN3D_JOINT_REPAIR_DIR)]} { set repair_dir $::env(PIN3D_JOINT_REPAIR_DIR) }
if {$repair_dir ne ""} {
  # ensureWireParasitic tests for a reduced network. Keep the F3DGR
  # Pi/Elmore models available to resizer even on noncritical nets.
  set ::env(MYGR_STA_EAGER_REDUCE) 1
}
pin3d_joint_route $::env(PIN3D_JOINT_INPUT) $::env(PIN3D_JOINT_OUTPUT) \
  $::env(PIN3D_JOINT_FLUTE) $::env(PIN3D_JOINT_THREADS)
# The latest in-memory reference is a GR estimate. Leave route RC in place
# and never overwrite the reference with a new placement estimate.
pin3d_joint_sta_report joint_exit
if {$repair_dir ne ""} {
  source [file join [file dirname [info script]] joint_repair.tcl]
  pin3d_joint_repair $repair_dir
}
