"""Adversarial portable checkpoint and bond geometry checks. No EDA tools."""

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from util.check_handoff import check_handoff
from util.flat_netlist import read_verilog


ROOT = Path(__file__).resolve().parents[2]
FIXTURE = Path(__file__).parent / "fixtures/stage_exchange"


class HandoffTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        for ext in ("def", "sdc", "v"):
            for stem in ("before", "after"):
                shutil.copyfile(FIXTURE / f"3_legalize.{ext}", self.work / f"{stem}.{ext}")

    def check(self, stage="design-opt"):
        return check_handoff(self.work, "before", self.work, "after", stage=stage)

    def change(self, ext, old, new, stem="after"):
        path = self.work / f"{stem}.{ext}"
        text = path.read_text()
        self.assertIn(old, text)
        path.write_text(text.replace(old, new))

    def test_requires_consistent_views_and_preserved_constraints(self):
        original = self.check()
        self.assertEqual(original["physical"]["status"], "not_run")
        self.assertEqual(original["equivalence"]["status"], "not_run")
        for ext, text, replacement, error in [
            ("def", "20000 20000", "22000 22000", "DIEAREA"),
            ("def", "MICRONS 2000", "MICRONS 1000", "DBU"),
            ("def", "PLACED ( 2280 2800 ) N", "UNPLACED", "unplaced"),
            ("def", "COMPONENTS 1", "COMPONENTS 2", "COMPONENTS"),
            ("def", "BUF_X1_bottom", "BUF_X1", "tier"),
            ("def", "( u1 A )", "( u1 Z )", "Multiple connections"),
            ("def", "END DESIGN", "END", "Incomplete"),
            ("v", "module tiny", "module fake", "design mismatch"),
            ("v", ".A(A)", ".A(Z)", "connectivity"),
            ("v", "input A", "output A", "ports"),
            ("v", "BUF_X1", "INV_X1", "instances"),
            ("v", ".A(A)", ".A(A), .A(A)", "Duplicate"),
            ("v", "endmodule", "assign Z = ~A;\nendmodule", "Unsupported"),
            ("sdc", "current_design tiny", "current_design tiny\nreset_design", "SDC changed"),
        ]:
            with self.subTest(replacement=replacement):
                self.change(ext, text, replacement)
                with self.assertRaisesRegex(ValueError, error):
                    self.check()
                shutil.copyfile(FIXTURE / f"3_legalize.{ext}", self.work / f"after.{ext}")

    def test_fixed_macros_and_supply_grid(self):
        for stem in ("before", "after"):
            self.change("def", "PLACED ( 2280", "FIXED ( 2280", stem)
        self.change("def", "2280", "2500")
        with self.assertRaisesRegex(ValueError, "Fixed"):
            self.check()
        self.change("def", "2500", "2280")
        self.change("def", "NETS 2", "SPECIALNETS 1 ;\n- BOT_VDD + USE POWER + ROUTED M7 10 "
                    "( 1 2 ) ( 2 2 ) ;\nEND SPECIALNETS\nNETS 2", "before")
        with self.assertRaisesRegex(ValueError, "SPECIALNETS"):
            self.check()

    def test_placement_is_geometry_only(self):
        for ext in ("v", "def"):
            self.change(ext, "BUF_X1_bottom", "BUF_X2_upper")
        self.assertFalse(self.check()["masters_unchanged"])
        for stage in ("global-place", "placement", "legalize"):
            with self.assertRaisesRegex(ValueError, "Placement masters"):
                self.check(stage)

    def test_placement_cannot_rewire_both_views(self):
        self.change("v", ".A(A), .Z(Z)", ".A(Z), .Z(A)")
        self.change("def", "( u1 A )", "( u1 tmp )")
        self.change("def", "( u1 Z )", "( u1 A )")
        self.change("def", "( u1 tmp )", "( u1 Z )")
        with self.assertRaisesRegex(ValueError, "Placement connectivity"):
            self.check("legalize")

    def test_route_must_have_wires_for_each_signal(self):
        with self.assertRaisesRegex(ValueError, "Missing routing"):
            self.check("route")
        for pin in ("A", "Z"):
            self.change("def", f"( u1 {pin} )", f"( u1 {pin} ) + ROUTED M5 ( 1 2 ) ( 3 2 )")
        self.assertEqual(self.check("route")["output"]["unrouted_multi_pin_nets"], 0)

    def test_route_accepts_clock_taper_only_with_a_coordinate(self):
        for pin in ("A", "Z"):
            self.change("def", f"( u1 {pin} )", f"( u1 {pin} ) + ROUTED M2 TAPER")
        with self.assertRaisesRegex(ValueError, "Missing routing"):
            self.check("route")
        self.change("def", "M2 TAPER", "M2 TAPER ( 1 2 ) ( 3 2 )")
        self.assertEqual(self.check("route")["output"]["unrouted_multi_pin_nets"], 0)
        self.change("def", "M2 TAPER", "M2 TAPERRULE clock_0")
        self.assertEqual(self.check("route")["output"]["unrouted_multi_pin_nets"], 0)

    def test_structural_buses_escaped_names_and_aliases(self):
        _, ports, cells, pins = read_verilog(r"""
          module tiny (input [1:0] a, output z);
          wire x;
          RAM_upper \u/ram[0]  (.D({a[1],a[0]}), .Q(x));
          assign z = x;
          endmodule""")
        self.assertEqual(ports, {"a[0]": "INPUT", "a[1]": "INPUT", "z": "OUTPUT"})
        self.assertEqual(cells["u/ram[0]"], "RAM_upper")
        self.assertEqual(pins["u/ram[0]", "D[1]"], "a[1]")
        self.assertEqual(pins["PIN", "z"], "x")
        with self.assertRaisesRegex(ValueError, "alias loop"):
            read_verilog("module tiny (output z); assign z=x; assign x=z; endmodule")

    def test_bond_spacing_and_die_edges(self):
        script = """
source scripts_openroad/check_bonds.tcl
proc place_cut {x y} {
  global bucket
  pin3d_check_bond $x $y {0 0 100 100} 8 2 bucket
}
place_cut 1 0
place_cut 11 0
place_cut 92 92
foreach xy {{10 0} {1 0} {93 92} {-1 0} {10 9}} {
  if {![catch {place_cut {*}$xy}]} { exit 1 }
}
puts OK
"""
        result = subprocess.run(["tclsh"], cwd=ROOT, text=True, input=script, capture_output=True, check=True)
        self.assertEqual(result.stdout.strip(), "OK")
        self.assertEqual(result.stderr, "")
