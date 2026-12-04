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
# Evaluate the callback and route-DPL definitions directly from this revision.
set f [open $scripts/global_route.tcl];set g [read $f];close $f
# Extract each top-level proc; comments preceding it are valid Tcl.
set text ""
foreach l [split $g "\n"] {
  if {$text eq "" && ![string match "proc *" $l]} {continue}
  append text $l "\n"
  if {[info complete $text]} {uplevel #0 $text;set text ""}
}
if {[file exists $scripts/detailed_placement_utils.tcl]} {source $scripts/detailed_placement_utils.tcl}
# Do not run clock-net masking on a fixture with no timing libraries. Preserve
# apply_tier_policy itself, including its selection and publication of the tier.
foreach p {_apply_net_class_optimization_mask _apply_inactive_tier_cell_dont_touch _release_tier_cell_dont_touch _protect_pin3d_split_buffers _protect_pin3d_bridge_nets} {
  if {[llength [info commands $p]]} {rename $p saved_$p;proc $p {args} {}}
}
set cells [dict create upper [[ord::get_db_block] findInst old_buffer] bottom [[ord::get_db_block] findInst buffer_upper]]
rename log_cmd real_log_cmd
proc log_cmd {cmd args} {
  if {$cmd eq "detailed_placement"} {
    dict for {tier inst} $::cells {
      set seen [[$inst getMaster] getType]
      set expected [expr {$tier eq $::test_tier ? "CORE" : "COVER"}]
      if {$seen ne $expected} {error "wrong mask for $tier, expected $expected got $seen"}
    }
  }
  return [uplevel 1 [list real_log_cmd $cmd {*}$args]]
}
foreach test_tier {upper bottom} {
  apply_tier_policy $test_tier -fixlib 0 -rebuild_rows 0 -inactive_cell_mask 0
  ::grt::pin3d_incremental_dpl
  dict for {tier inst} $cells {if {[[$inst getMaster] getType] ne "CORE"} {error "type not restored"}}
  puts "NATIVE DPL callback verified $test_tier"
}
set ::env(PIN3D_DPL_MAX_DISPLACEMENT) "0 10"
if {![catch {::grt::pin3d_incremental_dpl} msg]} {error "failed DPL accepted"}
dict for {tier inst} $cells {if {[[$inst getMaster] getType] ne "CORE"} {error "type not restored after failure"}}
puts "FAILED DPL restored both tiers: $msg"
puts "TIER_DPL_PASS"
