"""Run both Layer-Flip routing passes with Tcl tool stubs and real audit writers."""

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
        (self.root / "cts_stage_common.tcl").touch()
        (self.root / "tier_metrics.tcl").write_text("proc cds_stage_metrics {args} {}")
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
        (self.root / "harvest.options").write_text("inherit 0 0\n")

    def stage(self, phase, **options):
        env = dict(PATH=os.environ["PATH"], FLOW_HOME=str(self.root), CADENCE_SCRIPTS_DIR=".",
                   LOG_DIR=".", RESULTS_DIR=".", OBJECTS_DIR=".", PA_SCRIPT_DIR=".", PA_PASS=phase,
                   PA_WORK=".", PA_OUTPUT=".", PA_DEF_IN="input.def", PA_V_IN="input.v",
                   PA_SDC_IN="input.sdc", PA_PYTHON=sys.executable,
                   MIN_ROUTING_LAYER="lo", MAX_ROUTING_LAYER="hi", PROCESS="7", CDS_RC_MODE="lef", LEF_FILES="tech.lef cell.lef", SKIP_STAGE_IMAGES="1",
                   **options)
        entry = "innovus_3d_route.tcl" if phase == "route" else f"pin_access/{phase}.tcl"
        run = subprocess.run(["tclsh", self.runner, CDS / entry], cwd=self.root,
                             env=env, text=True, capture_output=True)
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertIn(f"PIN_ACCESS_STAGE_COMPLETE {phase}", run.stdout)
        return run.stdout

    def test_harvest_and_route_use_distinct_views(self):
        harvest = self.stage("harvest", CDS_PIN_ACCESS_ITERATIONS="4")
        self.assertIn("TECH harvest.lef.path", harvest)
        self.assertIn("-bottomRoutingLayer hi", harvest)
        self.assertIn("-topRoutingLayer lo", harvest)
        self.assertIn("-droutePostRouteSwapVia false", harvest)
        self.assertRegex(harvest, r"pa_harvest_net_policy .*upper_suffix.txt")
        self.assertIn("-drouteEndIteration 4", harvest)
        self.assertEqual(harvest.count("CMD(CDS): routeDesign "), 1)
        self.assertFalse((self.root / "harvest.pg.wires.tsv").exists())
        self.assertFalse((self.root / "5_route.def").exists())

        route = self.stage("route")
        self.assertIn("TECH route.lef.path", route)
        self.assertIn("-bottomRoutingLayer lo", route)
        self.assertIn("-topRoutingLayer hi", route)
        self.assertNotIn("-droutePostRouteSwapVia", route)
        self.assertNotIn("restoreDesign", route)
        record = (self.root / "handoffs/route-legacy.tcl").read_text()
        self.assertIn("def_in ./4_cts.def", record)
        self.assertIn("def_out ./5_route.def", record)
        self.assertIn("enc_out ./demo_postRoute.enc", record)
        self.assertNotIn("input.def", record)

    def test_platform_harvest_policy_does_not_change_full_route(self):
        (self.root / "harvest.options").write_text("0 1 1\n")
        harvest = self.stage("harvest", CDS_PIN_ACCESS_ITERATIONS="5", CDS_ROUTE_USE_AUTO_VIA="1")
        self.assertIn("-routeUseAutoVia false", harvest)
        self.assertNotIn("-droutePostRouteSwapVia", harvest)
        self.assertLess(harvest.index("CMD(CDS): ecoRoute -fix_drc"), harvest.index("verify_drc"))
        route = self.stage("route", CDS_ROUTE_USE_AUTO_VIA="1")
        self.assertIn("-routeUseAutoVia true", route)
        self.assertIn("-drouteEndIteration 20", route)
        self.assertNotIn("CMD(CDS): ecoRoute", self.stage("harvest", SKIP_CDS_ROUTE_REPAIR="1"))

    def test_harvest_does_not_reuse_the_original_qrc_deck(self):
        env = dict(PATH=os.environ["PATH"], FLOW_HOME=str(self.root), PA_SCRIPT_DIR=".",
                   PA_WORK=".", CDS_RC_MODE="qrc", QRC_FILE="forward.qrc", LEF_FILES="tech.lef")
        for same_path, message in ((False, "requires harvest_qrc"), (True, "distinct QRC deck")):
            if same_path:
                (self.root / "harvest.qrc.path").write_text(str(self.root / "forward.qrc"))
            run = subprocess.run(["tclsh", self.runner, CDS / "pin_access/harvest.tcl"], cwd=self.root,
                                 env=env, text=True, capture_output=True)
            self.assertNotEqual(run.returncode, 0)
            self.assertIn(message, run.stderr)

    def test_named_launcher_and_native_error_gate(self):
        # A dispatcher may select the program from argv[0], even through a symlink.
        wrapper = self.root / "dispatcher"
        wrapper.write_text("""#!/bin/sh
printf '%s\\n' "${0##*/}" > "$FLOW_HOME/invocation"
echo '**ERROR: native failure'
echo 'PIN_ACCESS_STAGE_COMPLETE harvest'
""")
        wrapper.chmod(0o700)
        launcher = self.root / "innovus"
        launcher.symlink_to(wrapper)
        platform = CDS.parent / "platforms/nangate45_3D"
        results = self.root / "results"
        results.mkdir()
        (results / "4_cts.def").write_text("""COMPONENTS 1 ;
- u x_upper + PLACED ( 0 0 ) N ;
END COMPONENTS
SPECIALNETS 0 ;
END SPECIALNETS
NETS 0 ;
END NETS
""")
        (results / "4_cts.v").write_text("x_upper u ();\n")
        (results / "4_cts.sdc").touch()
        env = dict(PATH=os.environ["PATH"], FLOW_HOME=str(self.root), CADENCE_SCRIPTS_DIR=str(CDS),
                   RESULTS_DIR=str(results), LOG_DIR="logs", OBJECTS_DIR="objects", REPORTS_DIR="reports",
                   PLATFORM_DIR=str(platform), DESIGN_NAME="fixture", PYTHON_EXE=sys.executable,
                   INNOVUS_EXE=str(launcher), LEF_FILES=str(platform / "lef/nangate45_3D.lef"),
                   LIB_FILES="fixture.lib", MIN_ROUTING_LAYER="M2", MAX_ROUTING_LAYER="M2_m")
        run = subprocess.run(["bash", CDS / "pin_access/run.sh"], cwd=self.root, env=env,
                             text=True, capture_output=True)
        self.assertNotEqual(run.returncode, 0)
        self.assertEqual((self.root / "invocation").read_text().strip(), "innovus")
        self.assertIn("Innovus harvest did not complete", run.stderr)
        self.assertTrue((results / "5_route.incomplete").exists())
        self.assertFalse((results / "5_route.def").exists())

    def test_default_harvest_uses_one_iteration(self):
        harvest = self.stage("harvest")
        self.assertRegex(harvest, r"(?m)-drouteEndIteration 1$")
        self.assertIn("-routeWithTimingDriven true", harvest)
        self.assertIn("-routeWithSiDriven true", harvest)

    def test_timing_driven_routing_does_not_change_si(self):
        for phase in ("harvest", "route"):
            log = self.stage(phase, TIMING_DRIVEN_ROUTING="0")
            self.assertIn("-routeWithTimingDriven false", log)
            self.assertIn("-routeWithSiDriven true", log)
            log = self.stage(phase, TIMING_DRIVEN_ROUTING="1", CDS_ROUTE_SI_DRIVEN="0")
            self.assertIn("-routeWithTimingDriven true", log)
            self.assertIn("-routeWithSiDriven false", log)

    def test_short_harvest_keeps_checks_and_full_route_options(self):
        harvest = self.stage("harvest", CDS_PIN_ACCESS_ITERATIONS="0")
        self.assertIn("-drouteEndIteration 0", harvest)
        self.assertIn("-routeWithTimingDriven false", harvest)
        self.assertIn("-routeWithSiDriven false", harvest)
        self.assertLess(harvest.index("pa_harvest_net_policy"), harvest.index("routeDesign"))
        self.assertIn("verify_drc", harvest)
        self.assertIn("verify_connectivity", harvest)
        route = self.stage("route", CDS_PIN_ACCESS_ITERATIONS="0", DETAILED_ROUTE_END_ITERATION="5")
        self.assertIn("-drouteEndIteration 5", route)
        self.assertIn("-routeWithTimingDriven true", route)
        self.assertIn("-routeWithSiDriven true", route)

    def test_only_optional_eco_is_skipped(self):
        for skip, enabled, expect_eco in (("0", "1", True), ("1", "1", False), ("0", "0", False)):
            log = self.stage("route", SKIP_CDS_ROUTE_REPAIR=skip, CDS_ROUTE_DRC_ECO=enabled,
                             CDS_ROUTE_ARGS="-placementCheck")
            route = "CMD(CDS): routeDesign -placementCheck"
            protect = log.index("setNanoRouteMode -routeDesignFixClockNets true")
            self.assertLess(log.index("PRECHECK"), protect)
            self.assertLess(protect, log.index(route))
            self.assertEqual(log.count("CMD(CDS): routeDesign "), 1)
            self.assertEqual("CMD(CDS): ecoRoute -fix_drc" in log, expect_eco)
            self.assertLess(log.index(route), log.index("routed.signals.rpt"))
            self.assertLess(log.index("routed.connectivity.rpt"), log.index("CMD(CDS): saveDesign"))
            self.assertTrue((self.root / "injected.vias.tsv").is_file())
            self.assertFalse((self.root / "injected.wires.tsv").exists())
            self.assertTrue((self.root / "routed.vias.tsv").is_file())
            self.assertTrue((self.root / "routed.wires.tsv").is_file())
            self.assertFalse((self.root / "routed.pg.vias.tsv").exists())


if __name__ == "__main__":
    unittest.main()
