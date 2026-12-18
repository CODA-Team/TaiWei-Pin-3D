"""Check the real IO, macro and PDN entries with a small Innovus stub."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


CDS = Path(__file__).resolve().parents[2] / "scripts_cadence"
STUBS = r"""
source $::env(CADENCE_SCRIPTS_DIR)/utils.tcl
set lefs demo.lef
foreach name {init_design defIn _common_setup setGenerateViaMode deleteHaloFromBlock
              addHaloToBlock place_design refine_macro_place dbSet rebuild_rows_for_site
              dbSetFPlanCoreBox setPinAssignMode legalizePin fit dumpToGIF setViaGenMode setAddStripeMode} {
  proc $name {args} {}
}
set macro_status fixed
array set classes {std_upper core tie_upper coreTieLow ram_bottom block std_bottom core}
proc dbSet {path value} {
  if {$path eq "macro.pStatus"} {set ::macro_status $value}
  if {[regexp {^(.*)\.subClass$} $path -> masters]} {
    foreach name $masters {set ::classes($name) $value}
  }
}
proc dbGet {args} {
  if {[lrange $args 0 2] eq {-e -p head.libCells.name}} {
    return [array names ::classes [lindex $args end]]
  }
  if {[regexp {^(.*)\.subClass$} [lindex $args 0] -> masters] && $masters ne "macro.cell"} {
    set values {}
    foreach name $masters {lappend values $::classes($name)}
    return $values
  }
  switch -- $args {
    {-e top.fPlan.rows} {return {row1 row2}}
    {-d top.fPlan.coreBox} {return {{10 10 90 90}}}
    top.fPlan {return fplan}
    head.dbUnits {return 10}
    {-d head.mfgGrid} {return 2}
    {-e -p top.insts.pStatus placed} {return {}}
    macro.pStatus {return $::macro_status}
    macro.orient {return FN}
    {-d macro.pt} {return {{128 92}}}
    top.terms {return {d c b a vss vdd}}
    top.fPlan.box {return {{0 0 100 100}}}
    default {
      if {[lindex $args 0] eq "-p2"} {return macro}
      if {$args eq "macro.cell.name"} {return sram}
      if {[string match "macro.cell.*" $args]} {return block}
      return [string range $args 0 end-5]
    }
  }
}
proc editPin {args} {
  if {[info exists ::env(FAIL_IO)]} {error "pin edit failed"}
}
proc defOut {args} {
  if {$::macro_status ne "fixed"} {error "Macro not restored"}
  if {[lsearch -exact [array get ::classes] cover] >= 0} {error "Leaked COVER view"}
  set fh [open [lindex $args end] w]
  puts $fh DEF
  close $fh
}
proc saveNetlist {path} {
  set fh [open $path w]
  puts $fh netlist
  close $fh
}
"""


class IOStages(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.env = dict(PATH=os.environ["PATH"], CADENCE_SCRIPTS_DIR=temp.name,
                        LOG_DIR=temp.name, RESULTS_DIR=temp.name, PLATFORM_DIR=temp.name,
                        IO_PLACER_H="H", IO_PLACER_V="V", SKIP_STAGE_IMAGES="1")
        for name in ("physical_stage", "stage_images", "utils", "io_placement_utils", "place_macro_util"):
            shutil.copy(CDS / f"{name}.tcl", self.root)
        (self.root / "lib_setup.tcl").write_text(STUBS)
        (self.root / "design_setup.tcl").write_text("set DESIGN demo")
        (self.root / "mmmc_setup.tcl").touch()
        shutil.copy(CDS / "tier_classification.tcl", self.root)
        (self.root / "tier_cell_policy.tcl").write_text(
            f"source {{{CDS / 'tier_cell_policy.tcl'}}}\n" + """
proc apply_tier_policy {tier args} {set ::env(PLACE_SITE) site_$tier}
proc rebuild_rows_for_site {site tier} {
  if {$tier eq "upper"} {return {0 0 10 10}}
  return {1 1 9 9}
}
""")
        for name in ("1_synth.sdc", "1_synth.v", "2_1_floorplan.def",
                     "2_3_floorplan_3d.def", "2_3_floorplan_3d.v"):
            (self.root / name).write_text(name)

    def stage(self, script, **options):
        result = subprocess.run(["tclsh", str(CDS / f"innovus_{script}.tcl")],
                                env={**self.env, **options}, cwd=self.root,
                                capture_output=True, text=True)
        if "FAIL_IO" in options:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("pin edit failed", result.stderr)
        else:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout

    def test_3dsyn_can_still_source_place_pin(self):
        script = self.root / "legacy.tcl"
        script.write_text(STUBS + """
proc editPin {args} {puts [list editPin {*}$args]}
proc legalizePin {args} {puts [list legalizePin {*}$args]}
source [lindex $argv 0]
""")
        result = subprocess.run(["tclsh", str(script), str(CDS / "place_pin.tcl")],
                                env=self.env, cwd=self.root, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        legacy = [line for line in result.stdout.splitlines()
                  if line.startswith(("editPin ", "legalizePin "))]
        self.assertEqual(len(legacy), 5)
        current = self.stage("3d_io_place")
        for cmd in legacy:
            self.assertIn(cmd, current)

    def test_io_order_layers_and_output(self):
        for dim in ("2d", "3d"):
            out = self.stage(f"{dim}_io_place", DESIGN_DIMENSION=dim.upper())
            edits = [line for line in out.splitlines() if "editPin -pin " in line]
            self.assertEqual(len(edits), 4)
            for line, args in zip(edits, (
                "a -layer V -side BOTTOM -assign {50.0 0}",
                "b -layer H -side RIGHT -assign {100 50.0}",
                "c -layer V -side TOP -assign {50.0 100}",
                "d -layer H -side LEFT -assign {0 50.0}",
            )):
                self.assertIn("editPin -pin " + args + " -snap TRACK", line)
            self.assertLess(out.index("-pinEditInBatch false"), out.index("legalizePin -keepLayer"))
        self.assertEqual((self.root / "2_2_floorplan_io.v").read_text(), "1_synth.v")
        self.assertEqual((self.root / "2_4_floorplan_io.v").read_text(), "netlist\n")

    def test_edit_error_closes_batch_before_exit(self):
        out = self.stage("3d_io_place", FAIL_IO="1")
        self.assertIn("-pinEditInBatch false", out)
        self.assertNotIn("legalizePin", out)
        self.assertFalse((self.root / "2_4_floorplan_io.def").exists())

    def test_pdn_shares_database_and_exports_only_after_upper(self):
        for ext in ("def", "v"):
            (self.root / f"2_5_place_macro_bottom.{ext}").write_text("input")
        bot = self.root / "bottom.tcl"
        top = self.root / "upper.tcl"
        bot.write_text('if {$macro_status ne "unplaced" || $classes(tie_upper) ne "cover" || $classes(ram_bottom) ne "block"} {error "bottom view"}\n'
                       'set ::bottom_grid built\nputs "building-bottom"')
        top.write_text('if {$classes(tie_upper) ne "coreTieLow" || $classes(ram_bottom) ne "cover"} {error "upper view"}\n'
                       'if {$::bottom_grid ne "built"} {error "missing bottom grid"}\nputs "building-upper"')
        # An image taken while the opposite block is still parked can change
        # its location and orientation. Observe the status at the snapshot.
        with (self.root / "stage_images.tcl").open("a") as f:
            f.write(r"""
proc cds::draw_stage {path view tier} {
  puts "PDN_SNAPSHOT $tier $::macro_status"
}
""")
        out = self.stage("3d_pdn", CDS_PDN_BOTTOM_TCL=str(bot), CDS_PDN_UPPER_TCL=str(top),
                         BOTTOM_SITE="site_b", UPPER_SITE="site_u", SKIP_STAGE_IMAGES="0")
        self.assertIn("PDN complete tier=upper rows=2", out)
        for tier in ("bottom", "upper"):
            self.assertIn(f"PDN_SNAPSHOT {tier} fixed", out)
        for cmd in ("init_design", "defIn", "defOut", "saveNetlist"):
            self.assertEqual(out.count(f"CMD(CDS): {cmd} "), 1)
        steps = ["2_5_place_macro_bottom.def", "rebuild_rows_for_site site_b bottom",
                 "building-bottom", "2_6_floorplan_pdn_bottom.png",
                 "setAddStripeMode -reset", "setViaGenMode -reset",
                 "rebuild_rows_for_site site_u upper", "dbSetFPlanCoreBox fplan 0 0 100 100",
                 "building-upper", "dbSetFPlanCoreBox fplan 10 10 90 90",
                 "2_6_floorplan_pdn_upper.png", "defOut -netlist -floorplan -unplaced"]
        indices = [out.index(step) for step in steps]
        self.assertEqual(indices, sorted(indices))
        for ext in ("def", "v", "sdc"):
            self.assertTrue((self.root / f"2_floorplan.{ext}").is_file())
            self.assertFalse((self.root / f"2_6_floorplan_pdn_bottom.{ext}").exists())
        self.assertIn("cds-3d-pdn-only", (self.root / "handoffs/pdn.tcl").read_text())

    def test_failed_upper_does_not_publish_bottom_as_final(self):
        for ext in ("def", "v"):
            (self.root / f"2_5_place_macro_bottom.{ext}").write_text("input")
        bottom = self.root / "bottom.tcl"
        upper = self.root / "upper.tcl"
        bottom.write_text('puts "building-bottom"')
        upper.write_text('error "upper PDN failed"')
        env = dict(self.env, BOTTOM_SITE="site_b", UPPER_SITE="site_u",
                   CDS_PDN_BOTTOM_TCL=str(bottom), CDS_PDN_UPPER_TCL=str(upper))
        result = subprocess.run(["tclsh", str(CDS / "innovus_3d_pdn.tcl")],
                                env=env, cwd=self.root, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("building-bottom", result.stdout)
        self.assertIn("upper PDN failed", result.stderr)
        self.assertNotIn("CMD(CDS): defOut", result.stdout)
        self.assertFalse((self.root / "handoffs/pdn.tcl").exists())

    def test_io_to_upper_then_bottom_macros_and_both_grids(self):
        self.stage("3d_io_place")
        self.env.update(MACRO_PLACE_HALO="4", MACRO_PLACE_HALO_UPPER="1 2")
        upper = self.stage("placeMacro_upper")
        self.assertIn("2_4_floorplan_io.def", upper)
        self.assertIn("addHaloToBlock -allMacro 1 2 1 2", upper)
        bottom = self.stage("placeMacro_bottom")
        for tier, out, halo in (("upper", upper, "1 2 1 2"), ("bottom", bottom, "4 4 4 4")):
            steps = [f"apply_tier_policy {tier}", f"rebuild_rows_for_site site_{tier} {tier}",
                     "deleteHaloFromBlock -allBlock", f"addHaloToBlock -cell sram {halo}",
                     f"addHaloToBlock -allMacro {halo}", "place_design -concurrent_macros",
                     "refine_macro_place", f"set_tier_macro_status {tier} fixed",
                     "pmu::snap_placed_to_mfg_grid", "defOut -floorplan"]
            indices = [out.index(step) for step in steps]
            self.assertEqual(indices, sorted(indices))
        recipes = {}
        for tier in ("bottom", "upper"):
            script = self.root / f"{tier}.tcl"
            script.write_text(f"puts building-{tier}")
            recipes[f"CDS_PDN_{tier.upper()}_TCL"] = str(script)
            recipes[f"{tier.upper()}_SITE"] = f"site_{tier}"
        out = self.stage("3d_pdn", **recipes)
        for tier in ("bottom", "upper"):
            start = out.index(f"rebuild_rows_for_site site_{tier} {tier}")
            end = out.index(f"building-{tier}")
            self.assertIn("deleteHaloFromBlock -allBlock", out[start:end])
            self.assertIn("addHaloToBlock -cell sram", out[start:end])
        self.assertEqual(out.count("defOut -netlist -floorplan -unplaced"), 1)
        self.assertEqual((self.root / "2_floorplan.sdc").read_text(), "1_synth.sdc")


if __name__ == "__main__":
    unittest.main()
