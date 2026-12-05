set dir [file dirname [info script]]
set ::env(OPENROAD_SCRIPTS_DIR) $::env(SCRIPTS)
set scratch $::env(TEST_TMPDIR)
set ::env(RESULTS_DIR) $scratch
set ::env(OBJECTS_DIR) $scratch
set ::env(LOG_DIR) $scratch
set ::env(REPORTS_DIR) $scratch
set ::env(FASTROUTE_TCL) $scratch/no-op.tcl
set ::env(GLOBAL_ROUTE_ARGS) -pin3d_injected_invalid_option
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
    # The real GRT entry still calls do_global_route/global_route below.
    proc ::deleteRoutingObstructions {} {}
    proc ::pin3d_prepare_route_local_trees {} {}
    return
  }
  if {$base eq "tier_local_tree.tcl" || $base eq "write_ref_sdc.tcl"} {return}
  set v [uplevel 1 [list true_source $f]]
  if {$base eq "load.tcl"} {
    proc ::load_design {args} {
      if {[info exists ::reject_load]} {error "loaded stale checkpoint"}
    }
  }
  if {$base eq "placement_utils.tcl"} {proc ::apply_tier_policy {tier args} {set ::pin3d_active_placement_tier $tier}}
  return $v
}
rename pin_access real_pin_access
proc pin_access {args} {}
rename exit real_exit
proc exit {args} {}
set stage $::env(OPENROAD_SCRIPTS_DIR)/global_route.tcl
set rc [catch {source $stage} msg opts]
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
foreach cmd {global_route estimate_parasitics set_propagated_clock all_clocks write_guides write_sdc} {
  rename $cmd original_$cmd
  proc $cmd {args} {}
}
proc write_sdc {path} {close [open $path w]}
source $stage
if {[file exists $scratch/5_1_grt.incomplete]} {error "successful retry left the sentinel"}
if {[file size $scratch/5_1_grt.odb] <= [string length "old successful run
"]} {error "retry did not write the new ODB"}
puts "GR_SUCCESSFUL_HANDOFF_AFTER_RETRY"
# Route-stage budgets apply to their own repair phase, and remain optional.
rename pin3d_detailed_placement_for_tier native_pin3d_detailed_placement_for_tier
proc pin3d_detailed_placement_for_tier {tier {limits {}}} {
  set ::observed_route_dpl [list $tier $limits]
}
rename pin3d_reapply_route_repair_masks native_pin3d_reapply_route_repair_masks
proc pin3d_reapply_route_repair_masks {tier} {}
set ::env(PIN3D_POST_DESIGN_DPL_MAX_DISPLACEMENT) {350 350}
set ::env(PIN3D_POST_TIMING_DPL_MAX_DISPLACEMENT) {150 150}
pin3d_incremental_route_after_repair upper design
if {$::observed_route_dpl ne {upper {350 350}}} {error "lost post-design displacement budget"}
pin3d_incremental_route_after_repair bottom timing
if {$::observed_route_dpl ne {bottom {150 150}}} {error "lost post-timing displacement budget"}
unset ::env(PIN3D_POST_TIMING_DPL_MAX_DISPLACEMENT)
pin3d_incremental_route_after_repair bottom timing
if {$::observed_route_dpl ne {bottom {}}} {error "unset post-timing budget changed the default"}
puts "GR_PHASE_DISPLACEMENT_PASS"
puts "GR_FAILURE_PASS"
