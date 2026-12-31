"""Exercise the real Union bond checker and metrics on a tiny OpenDB stand-in."""
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

from util.check_handoff import _physical


ROOT = Path(__file__).resolve().parents[2]
FIXTURE = r"""
source util/cross_tier_metrics.tcl
source scripts_openroad/tier_classification.tcl
source scripts_openroad/final_util.tcl
source scripts_openroad/check_bonds.tcl
set ::env(HB_CUT_LAYER) hb_layer
namespace eval ord {
  proc get_db_block {} { return block }
  proc get_db_tech {} { return tech }
}
namespace eval odb {
  variable dbWireDecoder_END_DECODE 0
  variable dbWireDecoder_TECH_VIA 1
  variable dbWireDecoder_VIA 2
  proc dbWireDecoder {} { return decoder }
}
proc decoder {op args} {
  global points wire index
  switch -- $op {
    begin { set wire [lindex $args 0]; set index -1 }
    next { return [expr {[incr index] < [llength $points($wire)]}] }
    getTechVia { return via }
    getPoint { return [lindex $points($wire) $index] }
    default { error "Unexpected decoder operation $op" }
  }
}
proc object {name args} { interp alias {} $name {} dict get $args }
object block getDieArea area getNets {mixed borrow}
object area xMin 0 yMin 0 xMax 100 yMax 100
object tech findLayer {hb_layer layer}
object layer getName hb_layer getWidth 8 getSpacing 2
object via getBoxes cut
object cut getTechLayer layer xMin -4 xMax 4 yMin -4 yMax 4
object mixed getName mixed getWire mixed getSWires {} getSigType SIGNAL getITerms {u1 b1} getBTerms {}
object borrow getName borrow getWire borrow getSWires {} getSigType SIGNAL getITerms {u2 u3} getBTerms {}
foreach {pin tier} {u1 upper b1 bottom u2 upper u3 upper} {
  object $pin getInst $pin getMaster $pin getMTerm $pin getSigType SIGNAL getName BUF_$tier
}
set points(mixed) {{10 10}}
set points(borrow) {{30 10} {50 10}}
"""


class SharingHandoffTest(unittest.TestCase):
    def inspect(self, change=""):
        script = FIXTURE + change + "\n" + r"""
if {[catch {
  pin3d_check_routed_bonds
  puts "FINAL_HB_VIAS [_count_hb_vias_from_openroad_db]"
  puts HANDOFF_CHECK_COMPLETE
} reason]} { puts stderr $reason; exit 1 }
"""
        return subprocess.run(["tclsh"], cwd=ROOT, input=script, capture_output=True, text=True)

    def test_return_pair_increases_physical_count_only(self):
        result = self.inspect()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertIn("FINAL_HB_VIAS 3", result.stdout.splitlines())
        with patch("util.check_handoff.subprocess.run", return_value=result):
            checks = _physical(Path("out.def"), Path("in.sdc"), "nangate45_3D", "gcd", "route")
        self.assertEqual((checks["cross_tier_signals"], checks["bond_cuts"]), (1, 3))

    def test_sharing_does_not_excuse_missing_or_colliding_bonds(self):
        for change, error in (
            ("set points(mixed) {}", "Missing hybrid bond on mixed"),
            ("set points(borrow) {{30 10} {19 10}}", "spacing violation"),
            ("set points(borrow) {{30 10} {97 10}}", "outside DIEAREA"),
        ):
            with self.subTest(change=change):
                result = self.inspect(change)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(error, result.stderr)
