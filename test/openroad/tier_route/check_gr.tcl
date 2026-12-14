set dir [file dirname [info script]]
set ::env(OPENROAD_SCRIPTS_DIR) $::env(SCRIPTS)
set scratch $::env(TEST_TMPDIR)
set ::env(RESULTS_DIR) $scratch
set ::env(OBJECTS_DIR) $scratch
set ::env(LOG_DIR) $scratch
set ::env(REPORTS_DIR) $scratch
set ::env(FASTROUTE_TCL) $scratch/no-op.tcl
foreach name [array names ::env SKIP_GRT_REPAIR*] {
  unset ::env($name)
}
set ::env(SKIP_INCREMENTAL_REPAIR) 1
set ::env(CELL_PAD_IN_SITES_DETAIL_PLACEMENT) 0
set ::env(CTS_LAYER) upper
close [open $scratch/no-op.tcl w]
read_lef $dir/tier_pg.lef
read_def $dir/tier_pg.def
set old [open $scratch/5_1_grt.odb w]; puts $old "old successful run"; close $old
rename source true_source
proc source {f} {
  set base [file tail $f]
  if {$base eq "deleteRoutingObstructions.tcl"} {
    # The real GRT entry still invokes native global_route below.
    proc ::deleteRoutingObstructions {} {}
    return
  }
  if {$base eq "tier_local_tree.tcl"} {
    error "Routing must not load the pre-CTS local-tree builder"
  }
  if {$base eq "write_ref_sdc.tcl"} {
    proc ::write_ref_sdc {path} {}
    return
  }
  set v [uplevel 1 [list true_source $f]]
  if {$base eq "load.tcl"} {
    proc ::load_design {args} {
      if {[info exists ::reject_load]} {error "loaded stale checkpoint"}
    }
  }
  if {$base eq "placement_utils.tcl"} {
    proc ::apply_tier_policy {tier args} {set ::pin3d_active_placement_tier $tier}
    proc ::pin3d_apply_netlist_masks {args} {
      # Model the router clearing locks when crossing an incremental boundary.
      [[ord::get_db_block] findInst old_buffer] setDoNotTouch 0
    }
  }
  if {$base eq "detailed_placement_utils.tcl" && [info exists ::observe_route_dpl]} {
    proc ::pin3d_detailed_placement_for_tier {tier {limits {}}} {
      if {![$::lock_inst isDoNotTouch]} {error "GRT failed to restore locks before DPL"}
      lappend ::observe_route_dpl [list $tier $limits]
    }
  }
  return $v
}
rename pin_access real_pin_access
proc pin_access {args} {}
rename exit real_exit
proc exit {args} {}
set stage $::env(OPENROAD_SCRIPTS_DIR)/global_route.tcl
# Reject a malformed option before loading the design or publishing an ODB.
set ::reject_load 1
set ::env(GLOBAL_ROUTE_ARGS) -congestion_iterations
set rc [catch {source $stage} msg opts]
if {!$rc || ![string match "*STA-0560*" $msg] ||
    ![file exists $scratch/5_1_grt.incomplete]} {error "Unsafe GRT retry: $msg"}
unset ::reject_load
set ::env(GLOBAL_ROUTE_ARGS) {}
set ::env(SKIP_STAGE_IMAGES) 1
set ::env(SKIP_REPORT_METRICS) 1
# Exercise the native error path separately, after argument validation.
rename global_route actual_global_route
proc global_route {args} {actual_global_route -pin3d_injected_invalid_option}
set rc [catch {source $stage} msg opts]
rename global_route {}
rename actual_global_route global_route
if {$rc == 0} {error "initial GR failure returned success"}
puts "NATIVE GR ERROR $msg"
if {![string match "*STA-0562*" $msg]} {error "lost original native GR error: $msg"}
if {![file exists $scratch/5_1_grt-failed.odb]} {error "missing diagnostic ODB"}
set f [open $scratch/5_1_grt.odb];set old [gets $f];close $f
if {$old ne "old successful run"} {error "failed run overwrote good ODB"}
if {[file exists $scratch/5_1_grt.sdc]} {error "failed run published a successful SDC"}
set ::reject_load 1
set rc [catch {source $::env(OPENROAD_SCRIPTS_DIR)/detail_route.tcl} msg]
if {!$rc || ![string match "*latest global routing run did not complete*" $msg]} {error "DRT accepted stale ODB: $msg"}
puts "STALE_HANDOFF_REJECTED $msg"
# Verify the retry clears its sentinel and publishes the new ODB. The first
# pass above exercised a native GRT exception. Here we stand in for the
# route/timing calculations so the fixture can exercise the successful handoff.
unset ::reject_load
set ::env(GLOBAL_ROUTE_ARGS) {}
set lock_inst [[ord::get_db_block] findInst old_buffer]
$lock_inst setDoNotTouch 1
foreach cmd {global_route estimate_parasitics set_propagated_clock all_clocks write_guides write_sdc} {
  rename $cmd original_$cmd
  proc $cmd {args} {}
}
proc write_sdc {path} {close [open $path w]}
proc repair_design {args} {
  lappend ::seen_repairs [list $::pin3d_active_placement_tier design]
}
proc repair_timing {args} {
  if {"-setup" in $args && "-hold" ni $args} {
    set phase setup
  } elseif {"-hold" in $args && "-setup" ni $args} {
    set phase hold
  } else {
    error "Expected one GRT repair phase, got $args"
  }
  lappend ::seen_repairs [list $::pin3d_active_placement_tier $phase]
}
source $stage
if {[file exists $scratch/5_1_grt.incomplete]} {error "successful retry left the sentinel"}
if {[file size $scratch/5_1_grt.odb] <= [string length "old successful run
"]} {error "retry did not write the new ODB"}
if {![$lock_inst isDoNotTouch]} {error "GRT dropped the input instance lock"}
puts "GR_SUCCESSFUL_HANDOFF_AFTER_RETRY"
# Exercise the actual stage loop to check that the two displacement
# budgets are forwarded to both tiers and that an unset budget stays optional.
set ::env(SKIP_INCREMENTAL_REPAIR) 0
set ::env(PIN3D_POST_DESIGN_DPL_MAX_DISPLACEMENT) {350 350}
set ::env(PIN3D_POST_TIMING_DPL_MAX_DISPLACEMENT) {150 150}
set ::observe_route_dpl {}
source $stage
set expected {{upper {350 350}} {upper {150 150}} {bottom {350 350}} {bottom {150 150}}}
if {$::observe_route_dpl ne $expected} {error "wrong route DPL budgets: $::observe_route_dpl"}
unset ::env(PIN3D_POST_TIMING_DPL_MAX_DISPLACEMENT)
set ::observe_route_dpl {}
source $stage
set expected {{upper {350 350}} {upper {}} {bottom {350 350}} {bottom {}}}
if {$::observe_route_dpl ne $expected} {error "unset timing budget changed the default: $::observe_route_dpl"}
puts "GR_PHASE_DISPLACEMENT_PASS"
# A stage override must win in both directions over a legacy design default.
set ::env(SKIP_GRT_REPAIR) 1
set ::observe_route_dpl {}
source $stage
if {[llength $::observe_route_dpl]} {error "GRT skipped repair but still legalized repaired cells"}
set ::env(SKIP_INCREMENTAL_REPAIR) 1
set ::env(SKIP_GRT_REPAIR) 0
source $stage
if {$::observe_route_dpl ne $expected} {error "explicit GRT repair did not override the design default"}
puts "GR_REPAIR_SWITCH_PASS"
# Check the initial route and both boundaries of every incremental reroute.
set ::env(GLOBAL_ROUTE_ARGS) {-grid_origin {0 0} -res -resistance_aware}
proc global_route {args} {
  incr ::route_calls
  set flags [lsearch -all -inline -glob $args -res*]
  if {[llength $flags] != $::env(TIMING_DRIVEN_ROUTING) || "-res" in $flags} {
    error "Wrong resistance-aware routing flag count in $args"
  }
  if {[lindex $args [expr {[lsearch -exact $args -grid_origin] + 1}]] ne "0 0"} {
    error "Missing grid override in $args"
  }
}
foreach ::env(TIMING_DRIVEN_ROUTING) {0 1} {
  set ::route_calls 0
  source $stage
  if {$::route_calls != 9} {error "Expected 1 initial and 8 incremental route calls"}
}
unset ::env(TIMING_DRIVEN_ROUTING)
set ::env(GLOBAL_ROUTE_ARGS) {}
proc global_route {args} {}
puts "GR_TIMING_DRIVEN_PASS"
# Observe actual stage dispatch, including the shared timing reroute. Each
# row sets the four child switches, expected commands and DPL limits per die.
foreach {switches phases budgets} {
  {0 0 0 0} {design setup hold} {{350 350} {}}
  {0 1 0 0} {design}            {{350 350}}
  {1 0 0 0} {setup hold}        {{}}
  {1 0 1 0} {hold}              {{}}
  {1 0 0 1} {setup}             {{}}
  {1 0 1 1} {}                  {}
} {
  foreach key {DESIGN TIMING SETUP HOLD} value $switches {
    set ::env(SKIP_GRT_REPAIR_$key) $value
  }
  set ::seen_repairs {}
  set ::observe_route_dpl {}
  source $stage
  set expected_repairs {}
  set expected_dpl {}
  foreach die {upper bottom} {
    foreach phase $phases { lappend expected_repairs [list $die $phase] }
    foreach limit $budgets { lappend expected_dpl [list $die $limit] }
  }
  if {$::seen_repairs ne $expected_repairs || $::observe_route_dpl ne $expected_dpl} {
    error "GRT switches $switches produced $::seen_repairs and DPL $::observe_route_dpl"
  }
  if {![$lock_inst isDoNotTouch]} {error "GRT switches $switches lost input lock"}
}
puts "GR_REPAIR_OPERATIONS_PASS"
puts "GR_FAILURE_PASS"
