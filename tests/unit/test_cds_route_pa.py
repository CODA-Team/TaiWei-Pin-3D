"""Run the three Cell-Flip entry paths with Tcl tool stubs and real audit writers."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


CDS = Path(__file__).resolve().parents[2] / "scripts_cadence"


class PinAccessStages(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        for name in ("utils", "physical_stage", "stage_images", "route_options"):
            shutil.copyfile(CDS / f"{name}.tcl", self.root / f"{name}.tcl")
        shutil.copyfile(CDS / "pin_access/db_audit.tcl", self.root / "db_audit.tcl")
        (self.root / "lib_setup.tcl").write_text("""
source utils.tcl
set lefs $::env(LEF_FILES)
puts "TECH [lindex $lefs 0]"
proc _common_setup {} {}
""")
        (self.root / "design_setup.tcl").write_text("set DESIGN demo")
        (self.root / "mmmc_setup.tcl").touch()
        (self.root / "anchors.py").write_text("print('PRECHECK')\n")
        self.runner = self.root / "runner.tcl"
        self.runner.write_text("""
foreach name {
  init_design defIn setNanoRouteMode routeDesign ecoRoute verify_drc verify_connectivity
  set_interactive_constraint_modes set_propagated_clock set_clock_propagation
  setDesignMode setMultiCpuUsage restoreDesign
} { proc $name {args} {} }
proc dbGet {args} {return {}}
proc getDesignMode {key} {return [expr {$key eq "-node" ? "unspecified" : 45}]}
proc all_constraint_modes {args} {return CON}
proc all_clocks {} {return clk}
foreach name {defOut saveNetlist saveDesign} {
  proc $name {args} {
    set f [open [lindex $args end] w]
    puts $f fixture
    close $f
  }
}
source [lindex $argv 0]
""")
        for name in ("input.def", "input.v", "input.sdc", "lower_suffix.txt", "upper_suffix.txt",
                     "route.lef.path", "harvest.lef.path"):
            (self.root / name).write_text(name)

    def stage(self, phase, **options):
        env = dict(PATH=os.environ["PATH"], FLOW_HOME=str(self.root), CADENCE_SCRIPTS_DIR=".",
                   LOG_DIR=".", RESULTS_DIR=".", OBJECTS_DIR=".", PA_SCRIPT_DIR=".", PA_PASS=phase,
                   PA_WORK=".", PA_OUTPUT=".", PA_DEF_IN="input.def", PA_V_IN="input.v",
                   PA_SDC_IN="input.sdc", PA_ENC_IN="demo_postRoute.enc.dat", PA_PYTHON=sys.executable,
                   PROCESS="7", CDS_RC_MODE="lef", LEF_FILES="tech.lef cell.lef", SKIP_STAGE_IMAGES="1",
                   **options)
        run = subprocess.run(["tclsh", self.runner, CDS / f"pin_access/{phase}.tcl"], cwd=self.root,
                             env=env, text=True, capture_output=True)
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertIn(f"PIN_ACCESS_STAGE_COMPLETE {phase}", run.stdout)
        return run.stdout

    def test_harvest_and_restore_use_distinct_views(self):
        harvest = self.stage("harvest", CDS_PIN_ACCESS_ITERATIONS="4")
        self.assertIn("TECH harvest.lef.path", harvest)
        self.assertIn("-drouteEndIteration 4", harvest)
        self.assertEqual(harvest.count("CMD(CDS): routeDesign "), 1)
        self.assertFalse((self.root / "harvest.pg.wires.tsv").exists())
        self.assertFalse((self.root / "5_route.def").exists())

        restored = self.stage("restore")
        self.assertIn("TECH route.lef.path", restored)
        self.assertIn("restoreDesign demo_postRoute.enc.dat demo", restored)
        self.assertNotIn("CMD(CDS): routeDesign", restored)
        self.assertNotIn("CMD(CDS): defIn", restored)
        self.assertTrue((self.root / "restored.pg.wires.tsv").is_file())
        self.assertTrue((self.root / "handoffs/route-legacy.tcl").is_file())

    def test_only_optional_eco_is_skipped(self):
        for skip, enabled, expect_eco in (("0", "1", True), ("1", "1", False), ("0", "0", False)):
            log = self.stage("route", SKIP_CDS_ROUTE_REPAIR=skip, CDS_ROUTE_DRC_ECO=enabled,
                             CDS_ROUTE_ARGS="-placementCheck")
            route = "CMD(CDS): routeDesign -placementCheck"
            self.assertLess(log.index("PRECHECK"), log.index(route))
            self.assertEqual(log.count("CMD(CDS): routeDesign "), 1)
            self.assertEqual("CMD(CDS): ecoRoute -fix_drc" in log, expect_eco)
            self.assertLess(log.index(route), log.index("routed.signals.rpt"))
            self.assertLess(log.index("routed.connectivity.rpt"), log.index("CMD(CDS): saveDesign"))
            self.assertTrue((self.root / "injected.vias.tsv").is_file())
            self.assertFalse((self.root / "injected.wires.tsv").exists())
            self.assertTrue((self.root / "routed.pg.vias.tsv").is_file())


if __name__ == "__main__":
    unittest.main()
