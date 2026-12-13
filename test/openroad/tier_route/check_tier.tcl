set dir [file dirname [info script]]
set scripts $::env(SCRIPTS)
set ::env(OPENROAD_SCRIPTS_DIR) $scripts
set ::env(CTS_LAYER) upper
set ::env(REPORTS_DIR) $::env(TEST_TMPDIR)
foreach side {UPPER BOTTOM} {
  foreach term {TIEHI_CELL_AND_PORT TIELO_CELL_AND_PORT} {
    set ::env(${side}_${term}) UNUSED
  }
}
read_lef $dir/tier_pg.lef
read_def $dir/tier_pg.def
source $scripts/util.tcl
source $scripts/load.tcl
source $scripts/placement_utils.tcl
# Both a movable cell and a user FIXED cell share the inactive tier.
source $scripts/cts_stage_common.tcl
set block [ord::get_db_block]
set fixed [$block findInst fixed_clock]
set movable [$block findInst old_buffer]
set original [$fixed getPlacementStatus]
set frozen [or_cts_freeze_tier upper]
if {[$movable getPlacementStatus] ne "FIRM" || [dict exists $frozen fixed_clock]} {
  error "CTS did not distinguish temporary locks from pre-existing FIXED status"
}
or_cts_restore_tier $frozen
if {[$fixed getPlacementStatus] ne $original || [$movable getPlacementStatus] ne "PLACED"} {
  error "CTS failed to restore original placement statuses"
}
puts "CTS_FIXED_PASS"

# DEF does not carry resizer locks. Serialize only locks from the design
# after releasing the temporary masks, and replay the SDC on a clean block.
source $scripts/placement_opt_utils.tcl
set supply [$block findNet TOP_VDD]
set bus_cell [odb::dbInst_create $block [$movable getMaster] {state\[3\]$_DFF_}]
set bus_net [odb::dbNet_create $block {data\[7\]}]
$bus_cell setDoNotTouch 1
$bus_net setDoNotTouch 1
$movable setDoNotTouch 1
$supply setDoNotTouch 1
set original_locks [pin3d_capture_placement_locks]
$movable setDoNotTouch 0
$fixed setDoNotTouch 1
pin3d_restore_placement_locks $original_locks -release_tier_locks
set lock_sdc [file join $::env(TEST_TMPDIR) cts_locks.sdc]
pin3d_append_cts_locks $lock_sdc
$bus_cell setDoNotTouch 0
$bus_net setDoNotTouch 0
$movable setDoNotTouch 0
$supply setDoNotTouch 0
source $lock_sdc
if {[pin3d_capture_placement_locks] ne $original_locks} {
  error "CTS lock handoff lost design locks or leaked a tier mask"
}
$bus_cell setDoNotTouch 0
$bus_net setDoNotTouch 0
$movable setDoNotTouch 0
$supply setDoNotTouch 0
odb::dbInst_destroy $bus_cell
odb::dbNet_destroy $bus_net
puts "CTS_LOCK_HANDOFF_PASS"

# Load the same reusable DPL and incremental routing callbacks as GRT.
source $scripts/detailed_placement_utils.tcl
source $scripts/global_route_utils.tcl
# Do not run clock-net masking on a fixture with no timing libraries. Preserve
# apply_tier_policy itself, including its selection and publication of the tier.
foreach p {_apply_net_class_optimization_mask _apply_inactive_tier_cell_dont_touch _release_tier_cell_dont_touch} {
  if {[llength [info commands $p]]} {rename $p saved_$p;proc $p {args} {}}
}
set cells [dict create upper [[ord::get_db_block] findInst old_buffer] bottom [[ord::get_db_block] findInst buffer_upper]]
set bottom_macro [[[ord::get_db_block] findInst memory2] getMaster]
if {[$bottom_macro getType] ne "BLOCK"} {error "Expected full-view bottom macro to be BLOCK"}
rename log_cmd real_log_cmd
proc log_cmd {cmd args} {
  if {$cmd eq "detailed_placement"} {
    dict for {tier inst} $::cells {
      set seen [[$inst getMaster] getType]
      set expected [expr {$tier eq $::test_tier ? "CORE" : "COVER"}]
      if {$seen ne $expected} {error "wrong mask for $tier, expected $expected got $seen"}
    }
    set expected_macro [expr {$::test_tier eq "bottom" ? "BLOCK" : "COVER"}]
    if {[$::bottom_macro getType] ne $expected_macro} {
      error "Wrong macro mask: expected $expected_macro, got [$::bottom_macro getType]"
    }
  }
  return [uplevel 1 [list real_log_cmd $cmd {*}$args]]
}
foreach test_tier {upper bottom} {
  apply_tier_policy $test_tier -fixlib 0 -rebuild_rows 0 -inactive_cell_mask 0
  ::grt::pin3d_incremental_dpl
  dict for {tier inst} $cells {if {[[$inst getMaster] getType] ne "CORE"} {error "type not restored"}}
  if {[$bottom_macro getType] ne "BLOCK"} {error "macro type not restored"}
  puts "NATIVE DPL callback verified $test_tier"
}
set ::env(PIN3D_DPL_MAX_DISPLACEMENT) "0 10"
if {![catch {::grt::pin3d_incremental_dpl} msg]} {error "failed DPL accepted"}
dict for {tier inst} $cells {if {[[$inst getMaster] getType] ne "CORE"} {error "type not restored after failure"}}
if {[$bottom_macro getType] ne "BLOCK"} {error "macro type not restored after failure"}
puts "FAILED DPL restored both tiers: $msg"
puts "TIER_DPL_PASS"
