# Drive the main Tcl in a fresh interpreter with deterministic STA/RSZ events.
# Keep the actual option resolver, margin conversion, skip rules and pass order.
set root [file normalize [file join [file dirname [info script]] .. .. ..]]
set scratch [exec mktemp -d]
close [open $scratch/3_legalize.sdc w]

proc run_case {scenario args} {
  set child [interp create]
  try {
    interp eval $child [list set scenario $scenario]
    interp eval $child [list set root $::root]
    interp eval $child [list set scratch $::scratch]
    interp eval $child {
      # Detach this interpreter's env array from the calling process.
      unset ::env
      array set ::env {
        DESIGN_OPT_CAP_MARGIN 25 DESIGN_OPT_SLEW_MARGIN 25 DESIGN_OPT_REMOVE_BUFFERS 0
        DESIGN_OPT_INIT_CAP_MARGIN 10 DESIGN_OPT_INIT_SLEW_MARGIN 10
        DESIGN_OPT_SETUP_MARGIN_PCT 4.0 DESIGN_OPT_POST_SETUP_MARGIN_PCT 0.8
        DESIGN_OPT_RECOVER_POWER 0 DESIGN_OPT_RECOVER_POWER_ITERS 2 TNS_END_PERCENT 100
        PIN3D_LOCAL_TREE_ENABLE 0 TIELO_CELL_AND_PORT tie_lo TIEHI_CELL_AND_PORT tie_hi
      }
      set env(REPORTS_DIR) $scratch
      set env(RESULTS_DIR) $scratch
      set env(OPENROAD_SCRIPTS_DIR) $root/scripts_openroad
      foreach f {load util design_opt_options stage_record} { source $env(OPENROAD_SCRIPTS_DIR)/$f.tcl }
      source $root/scripts_openroad/prects_utils.tcl
      rename source load_script
      proc source {path} {}
      proc exit {} {}
      proc puts {args} {}
      set calls {}
      set tier none
      set round 0
      set setup 0
      set power 0
      namespace eval utl {}
      namespace eval sta {}
      namespace eval rsz {}
      foreach name {utl::set_metrics_stage pin3d_restore_placement_locks pin3d_connect_existing_stdcell_pg
                    pin3d_save_tier_image pin3d_clear_macro_halos pin3d_metrics_invalidate_cache
                    pin3d_capture_placement_locks pin3d_detailed_placement_args} {
        proc $name {args} {}
      }
      proc _pin3d_metric_report_mode {} { return [_get PIN3D_METRIC_REPORT_MODE off] }
      proc report_placement_metrics {phase point} { lappend ::calls [list $phase metrics $point] }
      proc load_design {path args} { lappend ::calls [list input [file extension $path]] }
      proc pin3d_resolve_allow_net {tier} { return all }
      proc pin3d_with_tier_view {tier body} {
        set ::round 0
        set ::setup 0
        set ::power 0
        uplevel 1 $body
      }
      proc pin3d_tie_lib_pin {spec} { return $spec }
      proc all_clocks {} { return {3.0 2.0 0.0} }
      proc get_property {clock property} { return $clock }
      proc sta::worst_slack {mode} {
        if {$mode eq "-min"} { return [expr {$::scenario eq "hold" ? -0.01 : 0.01}] }
        if {$::scenario in {power hold} && !$::power} { return 0.1 }
        return -0.1
      }
      proc sta::worst_slack_vertex {mode} { return [expr {$::scenario eq "no_path" ? "NULL" : "v"}] }
      proc sta::max_fanout_min_slack {} {}
      proc sta::total_negative_slack {mode} { return -0.1 }
      proc sta::max_slew_violation_count {} { return 0 }
      proc sta::max_fanout_violation_count {} { return 0 }
      proc sta::max_capacitance_violation_count {} {
        return [expr {$::scenario in {existing new changed}}]
      }
      proc rsz::design_area {} { return [expr {$::scenario eq "changed" ? $::round : 42}] }
      proc rsz::repair_design_buffer_count {} { return 0 }
      proc ::pin3d::prects::local_overloads {tier counts} {
        if {$counts eq {0 0 0}} { return {} }
        if {$::setup && $::scenario in {new changed}} { return {new_pin 1} }
        return {existing_pin 1}
      }
      proc log_cmd {cmd args} {
        lappend ::calls [list $::tier $cmd {*}$args]
        switch -- $cmd {
          repair_design { incr ::round }
          repair_timing {
            if {"-recover_power" in $args} { incr ::power; return 1 }
            incr ::setup
          }
        }
      }
    }
    interp eval $child [list array set ::env $args]
    interp eval $child [list load_script $::root/scripts_openroad/design_opt_3d.tcl]
    return [interp eval $child {set calls}]
  } finally {
    interp delete $child
  }
}
proc check {cond} {
  if {![uplevel 1 [list expr $cond]]} { error "failed: $cond" }
}
proc commands {name} {
  return [lsearch -all -inline -index 1 -exact $::calls $name]
}
try {
  foreach {scenario designs timings} {no_path 2 0 existing 2 2 new 4 2 changed 4 4} {
    set calls [run_case $scenario]
    check {[llength [commands repair_design]] == $designs}
    check {[llength [commands repair_timing]] == $timings}
    check {[commands check_placement] eq {{upper check_placement -verbose} {bottom check_placement -verbose}}}
    check {[llength [commands write_db]] == 1 && [llength [commands write_def]] == 1}
    check {![llength [commands remove_buffers]]}
    check {[commands metrics] eq {{design_opt metrics after}}}
    check {[lsearch -exact $calls {design_opt metrics after}] > [lsearch -exact $calls {bottom check_placement -verbose}]}
    foreach cmd [commands repair_timing] {
      check {[lrange $cmd end-3 end] eq {-setup -setup_margin 0.08 -verbose}}
    }
  }
  set calls [run_case existing SKIP_DESIGN_OPT_REPAIR 1 SKIP_DESIGN_OPT_REPAIR_DESIGN 0 \
    SKIP_DESIGN_OPT_REPAIR_TIMING 0 SKIP_DESIGN_OPT_REPAIR_TIE_FANOUT 0 DESIGN_OPT_REMOVE_BUFFERS 1]
  foreach cmd {remove_buffers repair_design repair_timing repair_tie_fanout} {
    check {![llength [commands $cmd]]}
  }
  check {[llength [commands detailed_placement]] == 2 && [llength [commands check_placement]] == 2}
  check {![llength [commands estimate_parasitics]] && [commands metrics] eq {{design_opt metrics after}}}
  set calls [run_case no_path PIN3D_METRIC_REPORT_MODE summary]
  check {[commands metrics] eq {{design_opt metrics before} {design_opt metrics after}}}
  set calls [run_case no_path SKIP_DESIGN_OPT_REPAIR_TIMING 1 PIN3D_LOCAL_TREE_ENABLE 1]
  check {[llength [commands pin3d_build_local_trees_for_tier]] == 2 && [llength [commands repair_design]] == 2}
  set calls [run_case existing SKIP_DESIGN_OPT_REPAIR_DESIGN 1 SETUP_SLACK_MARGIN 0.02]
  check {![llength [commands repair_design]] && [llength [commands repair_timing]] == 2}
  foreach cmd [commands repair_timing] {
    check {[llength [lsearch -all $cmd -setup_margin]] == 1 && [lindex $cmd 3] == 0.02}
  }
  set calls [run_case power DESIGN_OPT_RECOVER_POWER 100]
  check {[llength [commands repair_design]] == 4 && [llength [commands repair_timing]] == 4}
  check {[lindex [commands repair_timing] 0] eq {upper repair_timing -recover_power 100 -verbose}}
  check {[lrange [lindex [commands repair_timing] 1] end-2 end] eq {-setup_margin 0.016 -verbose}}
  set calls [run_case hold DESIGN_OPT_RECOVER_POWER 100]
  check {![llength [commands repair_timing]]}
  close [open $scratch/3_legalize.odb w]
  set calls [run_case no_path DESIGN_OPT_REMOVE_BUFFERS 1 REPAIR_DESIGN_ARGS {-cap 10 -c 6 -slew 9}]
  check {[lindex $calls 0] eq {input .odb} && [llength [commands remove_buffers]] == 2}
  check {[lindex [commands repair_design] 0] eq {upper repair_design -verbose -cap_margin 6 -slew_margin 9}}
  close [open $scratch/3_legalize.odb.stale w]
  set calls [run_case no_path]
  check {[lindex $calls 0] eq {input .def}}
  puts "PASS: both dies, DRV identity, bounded cleanup, power guards, margins, skips and stale ODB"
} finally {
  file delete -force -- $scratch
}
