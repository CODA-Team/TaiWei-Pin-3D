set dir [file dirname [info script]]
read_lef $dir/tier_pg.lef
read_def $dir/tier_pg.def
set b [ord::get_db_block]
source [file join $::env(SCRIPTS) pdn_macro_utils.tcl]
proc net_of {inst pin} {
  set n [[[$::b findInst $inst] findITerm $pin] getNet]
  if {$n in {NULL ""}} {return ""}
  return [$n getName]
}
proc assert_equal {actual expected what} {
  if {$actual ne $expected} {error "$what expected '$expected', got '$actual'"}
}
set aon [odb::dbNet_create $b ALWAYS_ON]
$aon setSigType POWER
[[$b findInst other_domain] findITerm VDD] connect $aon
# This is a deliberately explicit connection to a canonical PG domain.
set xt [[$b findInst fixed_clock] findITerm VSS]
$xt connect [$b findNet BOT_VSS]
if {[llength [info commands pin3d_connect_existing_stdcell_pg]]} {
  pin3d_connect_existing_stdcell_pg
} else {
  # Replay the original platform's real connection rules for this fixture.
  set f [open $::env(PDN_RULES)]
  set collect 0
  while {[gets $f line] >= 0} {
    if {$line eq "clear_global_connect"} {set collect 1}
    if {$collect && [regexp {^(clear_global_connect|add_global_connection|pin3d_add_macro_global_connections|global_connect)( |$)} $line]} {
      eval $line
      if {$line eq "global_connect"} {break}
    }
  }
  close $f
}
assert_equal [net_of buffer_upper VDD] BOT_VDD "master over conflicting instance name"
assert_equal [net_of old_buffer VDD] TOP_VDD "unnamed repair buffer"
assert_equal [net_of fixed_clock VDD] TOP_VDD "standard-cell COVER"
assert_equal [net_of other_domain VDD] ALWAYS_ON "independent supply"
assert_equal [net_of fixed_clock VSS] BOT_VSS "explicit canonical supply"
assert_equal [net_of memory VDD] "" "COVER SRAM must use macro PG rules"
assert_equal [net_of memory2 VDD] "" "BLOCK SRAM must use macro PG rules"
$xt disconnect
pin3d_connect_existing_stdcell_pg
assert_equal [pin3d_connect_existing_stdcell_pg] 0 "idempotence"
foreach {tier vdd vss} {upper TOP_VDD TOP_VSS bottom BOT_VDD BOT_VSS} {
  pin3d_add_macro_global_connections $tier $vdd $vss
}
global_connect
assert_equal [net_of memory VDD] TOP_VDD "upper COVER SRAM"
assert_equal [net_of memory2 VSS] BOT_VSS "bottom BLOCK SRAM"
foreach n {TOP_VDD TOP_VSS BOT_VDD BOT_VSS} {
  check_power_grid -net $n
  puts "CONNECTED $n"
}
# This pin stays on the same logical net but loses contact with its physical rail.
[$b findInst old_buffer] setLocation 2000 7000
if {![catch {check_power_grid -net TOP_VDD} msg]} {error "Disconnected rail went undetected"}
puts "NEGATIVE PHYSICAL CONTROL $msg"
puts "TIER_PG_PASS"
