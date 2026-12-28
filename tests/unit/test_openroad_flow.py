"""Exercise the launcher, safe cleanup and tier metrics in temporary directories."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
LAUNCHER = Path("test/openroad/ORD_3D_NEW_FLOW.sh")
STAGE = Path("test/common/run_stage.sh")


class LauncherTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        for path in (LAUNCHER, STAGE, Path("test/common/flow_env.sh"), Path("Makefile"), Path("env.sh")):
            (self.root / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / path, self.root / path)
        self.config = Path("designs/demo_3D/tiny/config.mk")
        for name in (self.config, self.config.with_name("config2d.mk")):
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            (self.root / name).write_text("export DESIGN_NAME = tiny\nexport PLATFORM = demo_3D\n")
        platform = self.root / "platforms/demo_3D"
        platform.mkdir(parents=True)
        (platform / "config.mk").write_text("export CELL_PAD_IN_SITES_GLOBAL_PLACEMENT = 0\n")
        self.results = self.root / "results/demo_3D/tiny"
        self.dest = self.results / "next"
        self.dest.mkdir(parents=True)
        (self.dest / "keep").touch()
        self.record = self.root / "commands"
        make = self.root / "make"
        make.write_text('#!/usr/bin/env bash\nprintf "%s\\t%s\\n" "$RESULTS_DIR" "$*" >> commands\n')
        make.chmod(0o755)

    def launch(self, variant="next", target=None, success=True, **options):
        command = ["bash", str(STAGE if target else LAUNCHER), "demo_3D", variant, "openroad", "tiny"]
        if target:
            command.append(target)
        env = dict(options, PATH=f"{self.root}:{os.environ['PATH']}")
        result = subprocess.run(command, cwd=self.root, env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return self.record.read_text().splitlines() if self.record.exists() else []

    def test_tier_overrides_reach_only_netlist_optimization_stages(self):
        calls = self.launch(TIER_ALLOW_NET="all", PIN3D_ALLOW_NET_FLOW="on")
        stages = [line.split()[-1] for line in calls if "TIER_ALLOW_NET=all" in line]
        self.assertEqual(stages, ["ord-check-placement", "ord-design-opt", "ord-cts",
                                  "ord-cts-post", "ord-route-global"])
        self.assertEqual(sum("PIN3D_ALLOW_NET_FLOW=on" in line for line in calls), len(stages))

    def test_default_order_and_configs(self):
        lines = self.launch(PIN3D_GP_PENALTY="0.08", PIN3D_GP_TIMING_DRIVEN="0")
        targets = [line.split()[-1] for line in lines]
        self.assertEqual(targets, [
            "ord-check-placement", "clean_all", "ord-synth", "ord-floorplan", "ord-io", "ord-2d-opt", "ord-tier-partition",
            "ord-3d-floorplan", "ord-3d-io", "ord-place-macro-upper",
            "ord-place-macro-bottom", "ord-3d-pdn-only", "ord-global-place", "ord-legalize",
            "ord-design-opt", "ord-cts", "ord-cts-post", "ord-route-global", "ord-route-detail",
            "ord-final",
        ])
        self.assertTrue(all(line.startswith("./results/demo_3D/tiny/next\t") for line in lines))
        self.assertEqual([i for i, line in enumerate(lines) if "config2d.mk" in line], list(range(2, 7)))
        for option in ("PIN3D_GP_PENALTY=0.08", "PIN3D_GP_TIMING_DRIVEN=0"):
            self.assertEqual([line.split()[-1] for line in lines if option in line],
                             ["ord-check-placement", "ord-global-place"])

    def test_show_config_reads_both_halves_without_clean(self):
        lines = self.launch(target="ord-show-config")
        self.assertEqual(len(lines), 2)
        self.assertIn("config2d.mk", lines[0])
        self.assertIn("config.mk", lines[1])
        self.assertTrue(all(line.endswith(" ord-show-config") for line in lines))
        self.assertTrue((self.dest / "keep").is_file())

    def test_design_opt_overrides_reach_preflight_stage_and_aggregates(self):
        opts = dict(DESIGN_OPT_REMOVE_BUFFERS="0", DESIGN_OPT_INIT_CAP_MARGIN="8",
                    DESIGN_OPT_INIT_SLEW_MARGIN="7", DESIGN_OPT_CAP_MARGIN="11",
                    DESIGN_OPT_SLEW_MARGIN="12", DESIGN_OPT_SETUP_MARGIN_PCT="0",
                    DESIGN_OPT_POST_SETUP_MARGIN_PCT="0.5", DESIGN_OPT_RECOVER_POWER="50",
                    DESIGN_OPT_RECOVER_POWER_ITERS="3", SKIP_DESIGN_OPT_REPAIR_TIMING="0",
                    CAP_MARGIN="6", SLEW_MARGIN="9", SETUP_SLACK_MARGIN="0.03",
                    TNS_END_PERCENT="85", REPAIR_DESIGN_ARGS="-cap 5 -slew 6")
        for target in ("ord-check-design-opt", "ord-check-placement", "ord-design-opt", "ord-placement", "ord-3d-flow",
                       "ord-show-config", "ord-route-global", "ord-2d-opt"):
            calls = self.launch(target=target, **opts)
            self.record.unlink()
            for line in calls:
                for key, value in opts.items():
                    expected = "config2d.mk" not in line and (
                        target != "ord-route-global" or key == "REPAIR_DESIGN_ARGS")
                    self.assertEqual(line.count(f" {key}={value} "), int(expected), (target, key, line))

    def test_design_opt_preflight_protects_existing_variant(self):
        # Run the real Make/Tcl validator. Record any attempted cleanup or stage.
        (self.root / "make").write_text(
            '#!/usr/bin/env bash\n'
            'if [[ "${!#}" == ord-check-placement ]]; then exec "$REAL_MAKE" "$@"; fi\n'
            'echo "$*" >> commands\n')
        env = dict(REAL_MAKE=shutil.which("make"),
                   OPENROAD_SCRIPTS_DIR=str(ROOT / "scripts_openroad"))
        for key, value in (("PIN3D_GP_PENALTY", "0"), ("PIN3D_GP_TIMING_DRIVEN", "maybe"),
                           ("GLOBAL_PLACE_ARGS", "-density 0.8"),
                           ("DESIGN_OPT_REMOVE_BUFFERS", "flase"),
                           ("PIN3D_PORT_TREE_ENABLE", "flase"),
                           ("PIN3D_DPL_MAX_DISPLACEMENT_BOTTOM", "bad"),
                           ("DESIGN_OPT_RECOVER_POWER", "abc"),
                           ("DESIGN_OPT_CAP_MARGIN", "Inf"),
                           ("REPAIR_DESIGN_ARGS", "-sl")):
            self.launch(success=False, **env, **{key: value})
        prior = self.results / "prior"
        prior.mkdir()
        for name in ("1_synth.sdc", "partition.txt", "2_3_physical_synth.def", "2_3_physical_synth.v"):
            (prior / name).write_text("data")
        with (self.root / self.config).open("a") as stream:
            stream.write("DESIGN_OPT_RECOVER_POWER_ITERS = 0\n")
        self.launch(REUSE_2DPART_FROM_VARIANT="prior", success=False, **env)
        self.assertFalse(self.record.exists())
        self.assertEqual(list(self.dest.iterdir()), [self.dest / "keep"])
        # A command-line override must win even over an unconditional design setting.
        calls = self.launch(DESIGN_OPT_RECOVER_POWER_ITERS="1", **env)
        self.assertTrue(calls[0].endswith(" clean_all"))

    def test_one_stage_and_resume(self):
        single = self.launch(target="ord-2d-opt")
        self.assertEqual(len(single), 1)
        self.assertIn("config2d.mk", single[0])
        self.record.unlink()
        lines = self.launch(START_FROM="ord-2d-opt")
        self.assertEqual(single[0], lines[0])
        self.assertNotIn("clean_all", " ".join(lines))
        self.assertTrue(lines[-1].endswith("ord-final"))

    def test_partition_entry_points_use_the_2d_checkpoint(self):
        for target in ("ord-tier-partition", "ord-test-partition", "ord-3d-flow-2dpart"):
            line = self.launch(target=target, TIER_PARTITION_ARGS="-top_n 100")[-1]
            self.assertIn("config2d.mk", line)
            self.assertIn("TIER_PARTITION_ARGS=-top_n 100", line)

    def test_repair_switches_follow_their_stage_and_aggregate(self):
        stages = {
            "ord-floorplan": "SKIP_FLOORPLAN_REPAIR",
            "ord-2d-opt": "SKIP_2D_OPT_REPAIR",
            "ord-design-opt": "SKIP_DESIGN_OPT_REPAIR",
            "ord-cts": "SKIP_CTS_OWNER_REPAIR",
            "ord-cts-post": "SKIP_CTS_POST_REPAIR",
            "ord-route-global": "SKIP_GRT_REPAIR",
            "ord-route-detail": "SKIP_DRT_REPAIR",
        }
        opts = {name: "1" for name in stages.values()}
        opts["SKIP_GRT_REPAIR"] = "0"
        for line in self.launch(**opts):
            target = line.split()[-1]
            if target == "ord-check-placement":
                target = "ord-design-opt"
            actual = {word for word in line.split() if word.startswith("SKIP_")}
            expected = {f"{stages[target]}={opts[stages[target]]}"} if target in stages else set()
            self.assertEqual(actual, expected, target)

        for target, members in (
            ("ord-preplace", list(stages)[:2]),
            ("ord-3d-flow-2dpart", list(stages)[:2]),
            ("ord-placement", ["ord-design-opt"]),
            ("ord-route", ["ord-route-global", "ord-route-detail"]),
            ("ord-3d-flow", list(stages)[2:]),
        ):
            self.record.unlink()
            line, = self.launch(target=target, SKIP_INCREMENTAL_REPAIR="1",
                                GLOBAL_ROUTE_ARGS="-congestion_iterations 17", TIMING_DRIVEN_ROUTING="0", **opts)
            self.assertEqual("TIMING_DRIVEN_ROUTING=0" in line.split(), "ord-route-global" in members)
            for stage, name in stages.items():
                self.assertEqual(f"{name}={opts[name]}" in line.split(), stage in members, target)
            if "ord-route-global" in members:
                self.assertIn("GLOBAL_ROUTE_ARGS=-congestion_iterations 17", line)
                self.assertIn("SKIP_INCREMENTAL_REPAIR=1", line)

    def test_operation_switches_reach_make_including_explicit_zero(self):
        stages = {
            "ord-floorplan": "SKIP_FLOORPLAN_REPAIR_TIMING",
            "ord-2d-opt": "SKIP_2D_OPT_REPAIR_DESIGN",
            "ord-design-opt": "SKIP_DESIGN_OPT_REPAIR_TIE_FANOUT",
            "ord-cts": "SKIP_CTS_OWNER_REPAIR_CLOCK_NETS",
            "ord-cts-post": "SKIP_CTS_POST_REPAIR_TIMING",
            "ord-route-global": "SKIP_GRT_REPAIR_HOLD",
            "ord-route-detail": "SKIP_DRT_REPAIR_PDN_VIAS",
        }
        opts = {name: "1" for name in stages.values()}
        opts["SKIP_CTS_POST_REPAIR_TIMING"] = "0"
        for line in self.launch(**opts):
            target = line.split()[-1]
            if target == "ord-check-placement":
                target = "ord-design-opt"
            actual = {word for word in line.split() if word.startswith("SKIP_")}
            expected = {f"{stages[target]}={opts[stages[target]]}"} if target in stages else set()
            self.assertEqual(actual, expected, target)
        self.record.unlink()
        line, = self.launch(target="ord-3d-flow", **opts)
        for target, name in stages.items():
            self.assertEqual(f"{name}={opts[name]}" in line.split(),
                             target not in ("ord-floorplan", "ord-2d-opt"), target)

    def test_alternative_flows_get_their_own_repair_options(self):
        for target, name, config in (
            ("ord-3dsyn-handoff", "SKIP_FLOORPLAN_REPAIR_DESIGN", "config2d.mk"),
            ("ord-2d_flow", "SKIP_CTS_POST_REPAIR_TIMING", "config2d.mk"),
            ("ord-legalize-bottom", "SKIP_DESIGN_OPT_REPAIR_TIMING", "config.mk"),
            ("ord-detail-place-3d", "SKIP_3D_DP_REPAIR_TIE_FANOUT", "config.mk"),
            ("ord-cts-3d", "SKIP_CTS_3D_REPAIR_HOLD", "config.mk"),
        ):
            line, = self.launch(target=target, **{name: "1"})
            self.assertIn(f"{name}=1", line.split())
            self.assertIn(f"DESIGN_CONFIG={self.config.with_name(config)}", line.split())
            self.record.unlink()

    def test_2d_opt_fanout_and_late_repair_overrides(self):
        for target in ("ord-2d-opt", "ord-preplace", "ord-3d-flow-2dpart",
                       "ord-tier-partition", "ord-2d_flow", "ord-design-opt"):
            line = self.launch(target=target, MAX_FANOUT_2D="0", SKIP_2D_OPT_REPAIR_POST_DP="1")[-1]
            uses_opt = target in ("ord-2d-opt", "ord-preplace", "ord-3d-flow-2dpart")
            self.assertEqual("MAX_FANOUT_2D=0" in line.split(), uses_opt, target)
            self.assertEqual("SKIP_2D_OPT_REPAIR_POST_DP=1" in line.split(), uses_opt, target)

    def test_invalid_repair_switch_fails_before_clean(self):
        for limit in ("-1", "1.5", "foo"):
            self.launch(MAX_FANOUT_2D=limit, success=False)
        for name in ("SKIP_DRT_REPAIR", "SKIP_GRT_REPAIR_SETUP", "SKIP_CTS_3D_REPAIR_TIMING",
                     "SKIP_INCREMENTAL_REPAIR", "SKIP_2D_OPT_REPAIR_POST_DP"):
            self.launch(**{name: "2"}, success=False)
        self.assertFalse(self.record.exists())
        self.assertTrue((self.dest / "keep").exists())

    def test_invalid_paths_and_in_place_reuse_never_clean(self):
        for variant in ("", ".", "..", "../other", "other/run", "*", "a b"):
            self.launch(variant, success=False)
        for source in ("../other", "next", "absent"):
            self.launch(REUSE_2DPART_FROM_VARIANT=source, success=False)
        self.launch(START_FROM="ord-typo", success=False)
        self.assertFalse(self.record.exists())

    def test_feedback_preflight_and_copy(self):
        src = self.results / "prior"
        src.mkdir()
        for name in ("1_synth.sdc", "partition.txt", "2_3_physical_synth.def", "2_3_physical_synth.v"):
            (src / name).write_text("data")
        opts = dict(PIN3D_IO_FEEDBACK="1", REUSE_2DPART_FROM_VARIANT="prior")
        self.launch(success=False, **opts)
        self.assertFalse(self.record.exists())
        self.assertTrue((self.dest / "keep").exists())
        (src / "io_feedback_assignment.list").write_text("pins")
        marker = src / "partition.incomplete"
        marker.touch()
        self.launch(success=False, **opts)
        self.assertFalse(self.record.exists())
        self.assertTrue((self.dest / "keep").exists())
        marker.unlink()
        lines = self.launch(**opts)
        self.assertEqual([line.split()[-1] for line in lines[:3]],
                         ["ord-check-placement", "clean_all", "ord-pre"])
        self.assertEqual((self.dest / "io_feedback_assignment.list").read_text(), "pins")

    def test_clean_all_checks_every_directory_before_removal(self):
        def clean(*args):
            return subprocess.run(["make", f"DESIGN_CONFIG={self.config}", *args, "clean_all"],
                                  cwd=self.root, env={"PATH": os.environ["PATH"]}, capture_output=True)
        for options in (["FLOW_VARIANT="], ["FLOW_VARIANT=.."],
                        ["FLOW_VARIANT=next", "REPORTS_DIR=./results/demo_3D/tiny"]):
            self.assertNotEqual(clean(*options).returncode, 0)
            self.assertTrue((self.dest / "keep").exists())
        sibling = self.results / "other"
        sibling.mkdir()
        result = clean("FLOW_VARIANT=next")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.dest.exists())
        self.assertTrue(sibling.exists())


class TclTests(unittest.TestCase):
    """Exercise Tcl helpers and the mapper with an optional live OpenDB fixture."""

    def run_tcl(self, body):
        with tempfile.TemporaryDirectory() as temp:
            script = Path(temp) / "check.tcl"
            script.write_text(body)
            result = subprocess.run(["tclsh", str(script)], cwd=temp, capture_output=True,
                                    text=True, env=dict(os.environ, SCRIPTS=str(ROOT / "scripts_openroad")))
            self.assertEqual(result.returncode, 0, result.stderr)
            return result.stdout.strip()

    def test_repair_defaults_validation_and_native_options(self):
        self.run_tcl(r"""
set ::env(REPORTS_DIR) [pwd]
source $::env(SCRIPTS)/load.tcl
source $::env(SCRIPTS)/util.tcl
unset -nocomplain ::env(SKIP_TEST_REPAIR)
if {[stage_skip_repair SKIP_TEST_REPAIR] != 0} {error "default must allow repair"}
if {[stage_skip_repair SKIP_TEST_REPAIR 1] != 1} {error "lost design fallback"}
set ::env(SKIP_TEST_REPAIR) 0
if {[stage_skip_repair SKIP_TEST_REPAIR 1] != 0} {error "explicit zero ignored"}
set ::env(SKIP_TEST_REPAIR) 1
if {![stage_skip_repair SKIP_TEST_REPAIR]} {error "explicit skip ignored"}
set ::env(SKIP_TEST_REPAIR) typo
if {![catch {stage_skip_repair SKIP_TEST_REPAIR}]} {error "invalid skip accepted"}
set ::env(SKIP_TEST_REPAIR) 0
if {![repair_step_skipped SKIP_TEST_REPAIR 1]} {error "child overrode parent skip"}
if {[repair_step_skipped SKIP_TEST_REPAIR 0 1]} {error "ignored explicit zero"}
set ::env(SKIP_TEST_REPAIR) on
if {![legacy_repair_flag SKIP_TEST_REPAIR]} {error "lost legacy true"}
set ::env(SKIP_TEST_REPAIR) off
if {[legacy_repair_flag SKIP_TEST_REPAIR]} {error "lost legacy false"}
set ::env(SKIP_TEST_REPAIR) typo
if {![catch {legacy_repair_flag SKIP_TEST_REPAIR}]} {error "invalid legacy boolean accepted"}
set cts {-r BUF -re -buf_list {A B} -repair_clock_nets}
if {[omit_repair_option $cts -repair_clock_nets] ne {-r BUF -buf_list {A B}}} {
  error "CTS native repair was not isolated"
}
set drt {-re host -repair_pdn_vias M3 -verbose 1 -rep M4 -no_pin_access}
if {[omit_repair_option $drt -repair_pdn_vias] ne {-re host -verbose 1 -no_pin_access}} {
  error "DRT native repair was not isolated"
}
""")

    def test_power_counts_primary_inputs_and_excludes_buffer_outputs(self):
        exe = os.environ.get("OPENROAD_EXE") or shutil.which("openroad")
        if not exe:
            self.skipTest("OpenROAD is required for Liberty power and activity")
        with tempfile.TemporaryDirectory() as temp:
            work = Path(temp)
            (work / "seed.v").write_text("""
module fixture(input clk, input data, output q);
  wire buffered_clk;
  BUF_X1 buf0 (.A(clk), .Z(buffered_clk));
  DFF_X1 ff0 (.CK(buffered_clk), .D(data), .Q(q));
endmodule
""")
            (work / "check.tcl").write_text(r"""
set root $::env(FIXTURE_ROOT)
set ::env(REPORTS_DIR) [pwd]
set ::env(OPENROAD_SCRIPTS_DIR) $root/scripts_openroad
unset -nocomplain ::env(CORNERS) ::env(LIB_FILES_DEFAULT)
source $::env(OPENROAD_SCRIPTS_DIR)/report_metrics.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/final_util.tcl
set pd $root/platforms/nangate45
read_liberty $pd/lib/NangateOpenCellLibrary_typical.lib
read_lef $pd/lef/NangateOpenCellLibrary.tech.lef
read_lef $pd/lef/NangateOpenCellLibrary.macro.mod.lef
read_verilog seed.v
link_design fixture
create_clock -period 1 [get_ports clk]
set_propagated_clock [all_clocks]
set_power_activity -input -activity 0.2 -duty 0.5
report_power_with_inputs power.rpt

# Nangate45 at 1.1 V and 1 ns. Only clk and data have external drivers.
set scene [sta::cmd_scene]
set raw [lindex [sta::design_power $scene] 3]
set ck [[get_nets clk] capacitance $scene max]
set d [[get_nets data] capacitance $scene max]
set expected [expr {0.5 * 1.1**2 * (2e9 * $ck + 0.2e9 * $d)}]
set actual [expr {[_parse_total_power_from_finish_report power.rpt] - $raw}]
if {$expected <= 0 || abs($actual - $expected) > $expected * 1e-5} {
  error "Input power $actual W, expected $expected W"
}
""")
            result = subprocess.run(
                [exe, "-no_init", "-threads", "1", "-exit", "check.tcl"], cwd=work,
                env=dict(os.environ, FIXTURE_ROOT=str(ROOT)), text=True, capture_output=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_tier_view_scopes_component_and_anonymous_blockages(self):
        exe = os.environ.get("OPENROAD_EXE") or shutil.which("openroad")
        if not exe:
            self.skipTest("OpenROAD is required for blockages and master views")
        with tempfile.TemporaryDirectory() as temp:
            work = Path(temp)
            (work / "fixture.def").write_text("""VERSION 5.8 ;
DESIGN fixture ;
UNITS DISTANCE MICRONS 2000 ;
DIEAREA ( 0 0 ) ( 2000000 2000000 ) ;
COMPONENTS 2 ;
- u fakeram45_2048x39_upper + FIXED ( 0 0 ) N ;
- b fakeram45_2048x39_bottom + FIXED ( 1000000 0 ) N ;
END COMPONENTS
BLOCKAGES 3 ;
- PLACEMENT + SOFT + COMPONENT u RECT ( 0 0 ) ( 500000 500000 ) ;
- PLACEMENT + COMPONENT b RECT ( 1000000 0 ) ( 1500000 500000 ) ;
- PLACEMENT + SOFT RECT ( 0 1500000 ) ( 10000 1600000 ) ;
END BLOCKAGES
END DESIGN
""")
            script = work / "test.tcl"
            script.write_text(r"""
set platform $::env(FIXTURE_ROOT)/platforms/nangate45_3D
source $::env(FIXTURE_ROOT)/scripts_openroad/tier_view.tcl
read_lef $platform/lef/nangate45_3D.lef
foreach tier {upper bottom} {
  read_lef $platform/lef_$tier/fakeram_block/fakeram45_2048x39.$tier.lef
}
read_def fixture.def
set block [ord::get_db_block]
proc shapes {} {
  set result {}
  foreach b [$::block getBlockages] {
    set inst [$b getInstance]
    set box [$b getBBox]
    set owner [expr {$inst eq "NULL" ? "global" : [$inst getName]}]
    lappend result [list $owner [$b isSoft] [$box xMin] [$box xMax]]
  }
  return [lsort $result]
}
set initial [shapes]
foreach tier {upper bottom upper bottom} {
  set rc [catch {
    pin3d_with_tier_view $tier {
      set owners [lmap row [shapes] {lindex $row 0}]
      if {$owners ne [lsort [list global [string index $tier 0]]]} {error "leak: $owners"}
      set i [$block findInst [string index $tier 0]]
      set halo [odb::dbBlockage_create $block 10 10 20 20 $i]
      $halo setSoft
      odb::dbBlockage_create $block 30 30 40 40
      if {$tier eq "bottom"} {error "test cleanup"}
    }
  } msg]
  if {$rc && $msg ne "test cleanup"} {error $msg}
  if {[shapes] ne $initial} {error "bad restoration: [shapes]"}
  foreach i [$block getInsts] {
    if {[[$i getMaster] getType] ne "BLOCK"} {error "master not restored"}
  }
}
""")
            result = subprocess.run([exe, "-no_init", "-exit", str(script)], cwd=work,
                                    env=dict(os.environ, FIXTURE_ROOT=str(ROOT)), capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_tie_move_and_split_in_openroad(self):
        exe = os.environ.get("OPENROAD_EXE") or shutil.which("openroad")
        if not exe:
            self.skipTest("OpenROAD is required to exercise the actual DB and LEF pins")
        with tempfile.TemporaryDirectory() as temp:
            work = Path(temp)
            (work / "seed.v").write_text("""
module fixture (output a, output b, output c, output d);
  wire high, low, local_high;
  LOGIC1_X1 move_me (.Z(high));
  LOGIC0_X1 split_me (.Z(low));
  LOGIC1_X1 keep_me (.Z(local_high));
  INV_X1 s0 (.A(high), .ZN(a));
  INV_X1 s1 (.A(low), .ZN(b));
  INV_X1 s2 (.A(low), .ZN(c));
  INV_X1 s3 (.A(local_high), .ZN(d));
endmodule
""")
            script = work / "test.tcl"
            script.write_text(r"""
set root $::env(FIXTURE_ROOT)
foreach script {partition_io json_lite generate_3d_views_utils io_place_3d_helpers} {
  source $root/scripts_openroad/$script.tcl
}
proc log_cmd {args} { uplevel 1 $args }
read_lef $root/platforms/nangate45/lef/NangateOpenCellLibrary.tech.lef
read_lef $root/platforms/nangate45/lef/NangateOpenCellLibrary.macro.mod.lef
read_verilog seed.v
link_design fixture
set block [ord::get_db_block]
set parts {move_me 0 split_me 0 keep_me 1 s0 1 s1 0 s2 1 s3 1 a 1 b 0 c 1 d 1}
set paths {partition_path fixture def_out mapped.def v_out mapped.v}
set platform $root/platforms/nangate45_3D
read_lef -tech -tech_name pin3d $platform/lef/nangate45_3D.lef
foreach tier {upper bottom} {
  read_lef -library -tech_name pin3d $platform/lef_$tier/NangateOpenCellLibrary.macro.mod.$tier.lef
}
set specs {}
foreach {kind value} {HI 1 LO 0} {
  foreach tier {upper bottom} {
    set spec [list LOGIC${value}_X1_$tier Z]
    set ::env([string toupper $tier]_TIE${kind}_CELL_AND_PORT) $spec
    lappend specs $spec
  }
}
set stats [::pin3d::map_and_write $paths $parts [::pin3d::empty_cell_map] $specs]
foreach {key expected} {ties_moved 1 ties_copied 1 pins_reconnected 1 total_instances 8} {
  if {[dict get $stats $key] != $expected} { error "$key mismatch in $stats" }
}
::pin3d_io::infer_label_to_tier $parts
foreach {sink master} {s0 LOGIC1_X1_bottom s1 LOGIC0_X1_upper s2 LOGIC0_X1_bottom s3 LOGIC1_X1_bottom} {
  set net [[[$block findInst $sink] findITerm A] getNet]
  set drivers {}
  foreach pin [$net getITerms] {
    if {[[$pin getMTerm] getIoType] eq "OUTPUT"} {
      lappend drivers [[[$pin getInst] getMaster] getName]
    }
  }
  if {$drivers ne $master} { error "Wrong tie drivers: $sink $drivers" }
}
exit
""")
            result = subprocess.run([exe, "-no_init", "-threads", "1", "-exit", str(script)],
                                    cwd=work, env=dict(os.environ, FIXTURE_ROOT=str(ROOT)),
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("Tie move: move_me", result.stdout)
            self.assertIn("Tie copy: split_me", result.stdout)

    def test_point_queue_limits_and_stable_reduction(self):
        self.run_tcl(r"""
source $::env(SCRIPTS)/tier_partition_helpers.tcl
source $::env(SCRIPTS)/tier_partition_jobs.tcl
proc _get {name {fallback ""}} {
  if {[info exists ::opts($name)]} {return $::opts($name)}
  return $fallback
}
array set opts {NUM_CORES 8}
if {[dict get [partition_job_plan 11] jobs] != 2 || [partition_seed] != 1} {error "defaults"}
array set opts {PAR_JOBS 3 PAR_SEED 7 PAR_SEEDS_PER_POINT 4}
set plan [partition_job_plan 11]
if {[dict get $plan jobs] != 3 || [dict get $plan threads_per_job] != 2} {error "thread budget"}
if {[dict get [partition_job_plan 2] jobs] != 2} {error "point cap"}
set opts(NUM_CORES) 1
if {[dict get [partition_job_plan 11] jobs] != 1} {error "core cap"}
if {[partition_seed] != 7} {error "wrong seed"}
foreach bad {-1 2147483648 x} {
  set opts(PAR_SEED) $bad
  if {![catch {partition_seed}]} {error "accepted seed $bad"}
}
foreach bad {0 x} {
  set opts(PAR_JOBS) $bad
  if {![catch {partition_job_plan 11}]} {error "accepted jobs $bad"}
}
file mkdir queue
if {![partition_claim_point queue a] || [partition_claim_point queue a]} {error "claim"}
if {![catch {partition_claim_point missing a}]} {error "ignored queue error"}

# Equal scores must respect the planned order even if b finishes first.
set trials {}
set budget {target 10 tol 0}
set points [list {tag a} {tag b}]
foreach tag {b a} {
  dict set trials $tag [list [dict create tag $tag seed 7 cut 3 ub 1.0 feasible 1 abs_diff 7]]
}
set winner [partition_select_winner $trials $points UB_SWEEP $budget]
if {[dict get $winner tag] ne "a"} {error "unstable tie"}
set better [dict replace [lindex [dict get $trials b] 0] cut 2]
dict set trials b [list $better]
set winner [partition_select_winner $trials $points UB_SWEEP $budget]
if {[dict get $winner tag] ne "b"} {error "ignored sibling"}
dict lappend trials b $better
if {![catch {partition_select_winner $trials $points UB_SWEEP $budget}]} {error "repeated point"}
dict unset trials b
if {![catch {partition_select_winner $trials $points UB_SWEEP $budget}]} {error "missing point"}
""")

    def test_openroad_worker_failure_blocks_publication(self):
        exe = os.environ.get("OPENROAD_EXE") or shutil.which("openroad")
        if not exe:
            self.skipTest("OpenROAD is required for child process checks")
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            script = root / "worker.tcl"
            script.write_text(r"""
source $::env(SCRIPTS)/load.tcl
source $::env(SCRIPTS)/tier_partition_helpers.tcl
source $::env(SCRIPTS)/tier_partition_jobs.tcl
set rank [_get PIN3D_PAR_RANK 0]
set plan [partition_job_plan 11]
set points [partition_ub_points 1 6 11]
if {$rank == 1 && $::env(FAIL_CHILD)} {error "test failure"}
set result [partition_run_queue [info script] $plan $rank point $points {
  list $rank
}]
if {[dict size $result] != 11} {error "lost results $result"}
foreach point $points {
  set owner [dict get $result [dict get $point tag]]
  if {$owner ni {0 1}} {error "unexpected worker $owner"}
}
partition_write published $result
exit
""")
            for fail in ("1", "0"):
                env = dict(os.environ, SCRIPTS=str(ROOT / "scripts_openroad"), LOG_DIR=temp,
                           NUM_CORES="2", PAR_JOBS="2", PAR_SEED="1",
                           PAR_SEEDS_PER_POINT="3", FAIL_CHILD=fail)
                result = subprocess.run([exe, "-no_init", "-threads", "1", "-exit", str(script)],
                                        cwd=temp, env=env, capture_output=True, text=True, timeout=45)
                self.assertEqual(result.returncode == 0, fail == "0", result.stdout + result.stderr)
                self.assertEqual((root / "published").exists(), fail == "0")
                self.assertFalse(list(root.glob("tritonpart.*")))
                if fail == "1":
                    self.assertIn("TritonPart worker failed", result.stdout + result.stderr)

    def test_partition_budget_and_solver_guards(self):
        self.run_tcl(r"""
set ::env(REPORTS_DIR) [pwd]
source $::env(SCRIPTS)/load.tcl
source $::env(SCRIPTS)/util.tcl
source $::env(SCRIPTS)/tier_partition_helpers.tcl
set ::env(HB_LAYER_WIDTH_UM) 0.032
set ::env(HB_LAYER_SPACING_UM) 1.568
set ::env(HB_VIA_DENSITY) 0.5
set ::env(CUTS_PER_NET) 1
set ::env(CUT_TOL) 1
set budget [partition_cut_budget [partition_hb_geometry] 1327.0]
if {[dict get $budget target] != 259} { error "wrong heterogeneous budget" }
if {![dict get [partition_feasibility 260 $budget] feasible]} { error "ignored tolerance" }
if {[dict get [partition_feasibility 261 $budget] feasible]} { error "exceeded tolerance" }
set ::env(HB_LAYER_SPACING_UM) 0.968
if {[dict get [partition_cut_budget [partition_hb_geometry] 1327.0] target] != 663} {
  error "pitch override did not affect budget"
}
set ::env(CUTS_PER_NET) 2
if {[dict get [partition_cut_budget [partition_hb_geometry] 1327.0] target] != 331} {
  error "fractional cuts must round down"
}
foreach {key bad} {HB_VIA_DENSITY 1.1 HB_LAYER_WIDTH_UM 0 HB_LAYER_SPACING_UM -1
                   HB_LAYER_WIDTH_UM Inf HB_VIA_DENSITY NaN CUT_TOL -1 CUTS_PER_NET 0} {
  set before $::env($key)
  set ::env($key) $bad
  if {![catch {partition_hb_geometry}]} { error "accepted $key=$bad" }
  set ::env($key) $before
}
set ::env(TIER_PARTITION_ARGS) {-top_n 100 -v_wt_factors {1 2}}
partition_validate_solver_args [get_env_args TIER_PARTITION_ARGS]
foreach bad {{-seed 2} {-sol out} {-base_balance {0.2 0.8}} {-num_parts 3} {-top_n}} {
  set ::env(TIER_PARTITION_ARGS) $bad
  if {![catch {partition_validate_solver_args [get_env_args TIER_PARTITION_ARGS]}]} { error "accepted $bad" }
}
""")

    def test_partition_points_and_ranking(self):
        self.run_tcl(r"""
source $::env(SCRIPTS)/tier_partition_helpers.tcl
set ub [partition_ub_points 1 6 3]
if {[lmap pt $ub {dict get $pt tag}] ne {ub1.000000 ub3.500000 ub6.000000}} { error "UB" }
set bb [partition_bb_points {0.08 0.92} 0.01 0.06 2 1.0]
if {[lmap pt $bb {dict get $pt tag}] ne {bb0p090000 bb0p140000}} { error "BB" }
if {[partition_pin_side [lindex $bb 0] {ratio0 0.5 ratio1 0.5}] != 1} { error "BB tie" }
foreach bad {
  {partition_ub_points 0.0 0.0000001 3}
  {partition_bb_points {0.8 0.3} 0.01 0.06 2 1}
  {partition_bb_points {0.99 0.01} 0.01 0.06 2 1}
} {
  if {![catch $bad]} { error "accepted $bad" }
}
set best {feasible 1 balance_err 0.1 cut 20 ub 2}
set fewer {feasible 1 balance_err 0.2 cut 10 ub 3}
if {[candidate_better $fewer $best BB_SWEEP]} { error "ignored balance" }
if {![candidate_better $fewer $best UB_SWEEP]} { error "ignored cuts" }
if {[candidate_better $best $best UB_SWEEP]} { error "unstable tie" }
set excess {feasible 0 balance_err 0.0 cut 32 ub 2 abs_diff 2}
if {[candidate_better $excess $best BB_SWEEP]} { error "ignored feasibility" }
if {![candidate_better $excess [dict replace $excess abs_diff 3 cut 33] UB_SWEEP]} {
  error "ignored excess"
}
""")

    def test_port_labels_and_missing_assignments(self):
        output = self.run_tcl(r"""
source $::env(SCRIPTS)/partition_io.tcl
source $::env(SCRIPTS)/tier_partition_helpers.tcl
namespace eval ord { proc get_db_block {} { return block } }
proc block {method} { return {control data} }
proc control {method} { dict get {getName control getSigType SIGNAL getITerms a getBTerms pin} $method }
proc data {method} { dict get {getName data getSigType SIGNAL getITerms {a b} getBTerms {}} $method }
proc a {method} { return a }
proc b {method} { return b }
proc pin {method} { return pin }
set f [open part w]
puts $f "a 0\nb 1\npin 1"
close $f
set parts [::pin3d::parse_partition_file part]
puts [partition_cut_counts $parts legacy]
puts [partition_cut_counts $parts internal]
if {![catch {::pin3d::parse_partition_file missing}]} { error "missing assignment file" }
set f [open part w]
puts $f "a 0\nb 1"
close $f
set parts [::pin3d::parse_partition_file part]
puts [partition_cut_counts $parts legacy]
puts [catch {partition_cut_counts $parts assigned}]
""")
        self.assertEqual(output.splitlines(), ["legacy 1 assigned 2", "internal 1",
                                               "legacy 1 assigned N/A", "1"])

    def test_partition_reader_normalizes_names_and_rejects_conflicts(self):
        self.run_tcl(r"""
source $::env(SCRIPTS)/partition_io.tcl
set f [open part w]
puts $f {\top\/reg\[2\] 1}
close $f
set parts [::pin3d::parse_partition_file part]
if {[dict get $parts {top/reg[2]}] != 1} { error "lost bus name" }
set f [open part a]
puts $f {top/reg[2] 0}
close $f
if {![catch {::pin3d::parse_partition_file part} why] ||
    ![string match "Conflicting assignments*" $why]} { error $why }
""")

    def test_net_scope_and_inactive_cell_protection_are_independent(self):
        self.run_tcl(r"""
source $::env(SCRIPTS)/load.tcl
source $::env(SCRIPTS)/placement_utils.tcl
unset -nocomplain ::env(TIER_ALLOW_NET) ::env(ALLOW_NET) ::env(PIN3D_ALLOW_NET_FLOW)
foreach tier {upper bottom} {
  if {[pin3d_resolve_allow_net $tier] ne "${tier}_only"} { error "wrong default" }
  foreach {override value} {active active all all upper-only upper_only bottom-only bottom_only} {
    set ::env(TIER_ALLOW_NET) $override
    if {$value eq "active"} { set value "${tier}_only" }
    if {[pin3d_resolve_allow_net $tier] ne $value || $::env(TIER_ALLOW_NET) ne $override} {
      error "ignored or modified $override for $tier"
    }
  }
  unset ::env(TIER_ALLOW_NET)
}
set ::env(ALLOW_NET) bottom-only
if {[pin3d_resolve_allow_net upper] ne "bottom_only"} { error "legacy override" }
set ::env(TIER_ALLOW_NET) invalid
if {![catch {pin3d_resolve_allow_net upper}]} { error "invalid override accepted" }
set ::env(TIER_ALLOW_NET) active
set ::env(PIN3D_ALLOW_NET_FLOW) off
set net_class [pin3d_resolve_allow_net upper]
if {$net_class ne "all"} { error "master switch lost precedence" }
set ::env(UPPER_TIEHI_CELL_AND_PORT) hi
set ::env(UPPER_TIELO_CELL_AND_PORT) lo
unset -nocomplain ::env(DONT_USE_CELLS)
proc _apply_net_class_optimization_mask {class args} {lappend ::calls $class}
proc _apply_inactive_tier_cell_dont_touch {tier args} {lappend ::calls $tier}
set calls {}
apply_tier_policy upper -netlist_mask 0 -rebuild_rows 0
if {[llength $calls]} { error "geometry pass changed locks" }
apply_tier_policy upper -allow_net $net_class -rebuild_rows 0
if {$calls ne {all upper}} { error "mask mismatch: $calls" }
""")

    def test_port_tree_uses_only_loads_on_the_active_tier(self):
        self.run_tcl(r"""
source $::env(SCRIPTS)/placement_utils.tcl
source $::env(SCRIPTS)/tier_local_tree.tcl
proc net {method} {return {lo hi power out locked}}
proc pin {name method} {
  switch -- $method {
    isDoNotTouch {return [expr {$name eq "locked"}]}
    getInst - getMTerm {return $name}
    getMaster {return $name}
    getName {return [expr {$name eq "lo" ? "BUF_bottom" : "BUF_upper"}]}
    getSigType {return [expr {$name eq "power" ? "POWER" : "SIGNAL"}]}
    getIoType {return [expr {$name eq "out" ? "OUTPUT" : "INPUT"}]}
  }
}
foreach name {lo hi power out locked} {interp alias {} $name {} pin $name}
if {[::pin3d_local_tree::port_loads net upper] ne "hi"} {error "wrong upper loads"}
if {[::pin3d_local_tree::port_loads net bottom] ne "lo"} {error "wrong bottom loads"}
set ::env(PIN3D_LOCAL_TREE_FANOUT_PER_DRIVE) 24
set ::pin3d_local_tree::candidates(upper) {{1 small} {2 medium} {4 large}}
foreach {loads expected} {24 small 25 medium 49 large 100 large} {
  set choice [::pin3d_local_tree::choose_buffer upper $loads]
  if {[lindex $choice 2] ne $expected} {error "unexpected buffer for $loads loads"}
}
""")

    def test_cross_tier_delta_counts_added_clocks_and_data(self):
        self.run_tcl(r"""
source $::env(SCRIPTS)/tier_metrics.tcl
proc _clock_net_name_set {} {return {clk}}
foreach {path nets} {before {old stable} after {stable clk data}} {
  set out [open $path w]
  foreach net $nets {puts $out "$net | signal"}
  close $out
}
set stats [report_cross_tier_delta_attribution delta.rpt before after -quiet 1]
foreach {field expected} {
  before 2 after 3 added 2 removed 1 after_clock 1 after_data 2 added_clock 1 added_data 1
} {
  if {[dict get $stats ${field}_cross_tier_nets] != $expected} {error "wrong $field count"}
}
""")

    def test_innovus_uses_physical_io_and_excludes_supplies(self):
        self.run_tcl(r"""
set ::env(CADENCE_SCRIPTS_DIR) [file join $::env(SCRIPTS) .. scripts_cadence]
source $::env(CADENCE_SCRIPTS_DIR)/extract_report.tcl
proc dbGet {args} {
  set path [lindex $args end]
  if {$path eq "top.nets"} {return {power direct local remote ambiguous}}
  if {$path eq "hb_layer"} {
    switch -- [lindex $args end-1] {
      head.layers.name {return hb_layer}
      top.nets.vias.via.cutLayer.name {return {v1 v2 v3}}
      top.nets.sVias.via.cutLayer.name {return {v3 v4}}
    }
  }
  lassign [split $path .] net field
  switch -- $field {
    name { return $net }
    isPwrOrGnd { return [expr {$net eq "power"}] }
    instTerms { return [dict get {direct {upper bottom} local upper remote upper ambiguous upper} $net] }
    terms { return [dict get {direct {} local upper remote bottom ambiguous unknown} $net] }
    default { error "unexpected query $args" }
  }
}
proc tier_classify_inst_term_ptr {name} {return $name}
proc tier_classify_term_ptr {name} {return $name}
set stats [extract_cross_tier_net_stats list.rpt -mode full]
foreach {field count} {cross_tier_all 2 upper_bottom 1 upper_bottom_io 1 same_tier_io_nets 1 unknown 1} {
  if {[dict get $stats $field] != $count} {error "bad $field in $stats"}
}
set in [open list.rpt]
set data [read $in]
close $in
if {[regexp {local|ambiguous|power} $data]} {error "non-crossing in list"}
if {[count_hb_viaInst hb_layer] != 4} {error "physical via count must include special wires"}
""")

    def test_hb_vias_use_cut_layer_and_count_instances(self):
        self.run_tcl(r"""
source $::env(SCRIPTS)/tier_metrics.tcl
source $::env(SCRIPTS)/final_util.tcl
proc arbitrary_master {method} {return {cut1 cut2}}
proc hb_layer_42 {method} {return {other}}
proc cut1 {method} {return bond}
proc cut2 {method} {return bond}
proc other {method} {return via1}
proc bond {method} {return hb_layer}
proc via1 {method} {return via1}
set count 0
foreach via {arbitrary_master hb_layer_42 arbitrary_master} {
  incr count [_is_hb_via $via hb_layer cache]
}
if {$count != 2} {error "bad HB count $count"}
""")

    def test_port_only_net_spans_tiers_and_supply_is_excluded(self):
        self.run_tcl(r"""
source $::env(SCRIPTS)/partition_io.tcl
source $::env(SCRIPTS)/tier_partition_helpers.tcl
namespace eval ord {proc get_db_block {} {return block}}
proc block {method} {return {ports rail}}
proc ports {method} {dict get {getSigType SIGNAL getITerms {} getBTerms {pin0 pin1}} $method}
proc rail {method} {dict get {getSigType POWER} $method}
proc pin0 {method} {return a}
proc pin1 {method} {return b}
set counts [partition_cut_counts {a 0 b 1} assigned]
if {$counts ne "legacy 0 assigned 1"} {error $counts}
""")

    def test_crossing_and_io_are_distinct(self):
        output = self.run_tcl(r"""
source $::env(SCRIPTS)/placement_tier_metrics_policy.tcl
namespace eval ord { proc get_db_block {} { return block } }
proc block {method} { return {cross cross_io local_io unresolved} }
proc net {name method} { return [expr {$method eq "getSigType" ? "SIGNAL" : $name}] }
foreach name [block getNets] { interp alias {} $name {} net $name }
proc tier_net_structural_presence_detail_counts {net} {
  dict get {cross {1 1 0 0} cross_io {1 1 1 0} local_io {2 0 1 0} unresolved {1 0 1 1}} $net
}
proc tier_net_mixed_fanout_detail_counts {net} { return {0 0 0 0} }
set stats [dict get [_build_tier_metric_snapshot -mode summary] cross_stats]
foreach key {cross_tier_all inter_tier_nets same_tier_io_nets} { puts [dict get $stats $key] }
""")
        self.assertEqual(output.splitlines(), ["2", "2", "1"])


if __name__ == "__main__":
    unittest.main()
