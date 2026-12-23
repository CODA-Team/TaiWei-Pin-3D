"""Exercise tier net locks with distinct STA and OpenDB bus spellings."""
from pathlib import Path
import subprocess
import unittest


class TierNetMasks(unittest.TestCase):
    def test_odb_locks_and_tier_switches(self):
        scripts = Path(__file__).resolve().parents[2] / "scripts_openroad"
        result = subprocess.run(["tclsh"], cwd=scripts, capture_output=True, text=True,
                                input=r"""
source tier_masks.tcl
source placement_opt_utils.tcl
source clock_net_utils.tcl
namespace eval ord { proc get_db_block {} {return block} }
namespace eval sta { proc sta_to_db_net {obj} {return clk} }
proc get_nets {args} {error "unexpected name lookup: $args"}
array set names {up {u/a\[0\]} down {u/b\[1\]} plain plain mixed both
                 clk {u/clk\[2\]} user {u/keep\[0\]} power VDD ground VSS ignored io}
array set classes {up upper_only down bottom_only plain bottom_only mixed mixed
                   clk bottom_only user upper_only ignored ignore}
proc block {op args} {
  switch $op {
    getInsts {return {}}
    getNets {return [array names ::names]}
    findNet {
      foreach id [array names ::names] {
        if {$::names($id) eq [lindex $args 0]} {return $id}
      }
      return NULL
    }
    default {error $op}
  }
}
proc dbnet {id op args} {
  switch $op {
    getName {return $::names($id)}
    getSigType {
      if {$id in {power ground}} {return [string toupper $id]}
      return SIGNAL
    }
    isDoNotTouch {return $::locked($id)}
    setDoNotTouch {
      if {$id ne $::stuck} {set ::locked($id) [lindex $args 0]}
    }
    default {error $op}
  }
}
proc _net_optimization_class {id} {return $::classes($id)}
proc _clock_net_name_set {} {return [list [_pin3d_clock_db_name sta_clk]]}
proc check_masks {} {
  global names locked stuck
  set stuck ""
  foreach id [array names names] {
    interp alias {} $id {} dbnet $id
    set locked($id) [expr {$id in {user power ignored}}]
  }
  set input [pin3d_capture_placement_locks]
  foreach {mode skip expected} {
    upper_only 0 {down plain clk}
    bottom_only 0 {up}
    upper_only 1 {down plain}
    all 0 {}
  } {
    pin3d_apply_netlist_masks $mode keep -quiet 1 -skip_clock_nets $skip
    pin3d_restore_placement_locks $input
    foreach id [array names names] {
      set want [expr {$id in $expected || $id in {user power ignored}}]
      if {$locked($id) != $want} {error "$mode skip=$skip $id expected $want"}
    }
  }
  set stuck up
  if {![catch {pin3d_apply_netlist_masks bottom_only keep -quiet 1} msg] ||
      [string first $names(up) $msg] < 0} {error "unreported lock failure: $msg"}
}
if {[catch check_masks err]} {puts stderr $err; exit 1}
puts PASS
""")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertEqual(result.stdout.strip(), "PASS")
