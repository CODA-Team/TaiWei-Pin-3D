"""Inspect the real Make configuration without launching design tools."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]


class FlowConfigTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.work = Path(scratch.name)
        self.env = dict(PATH=os.environ["PATH"], USE_FLOW="openroad", WORK_HOME=scratch.name)

    def make(self, case, *options, config="config.mk", target="ord-show-config", **env):
        command = ["make", "-s", f"DESIGN_CONFIG=designs/{case}/{config}", *options, target]
        result = subprocess.run(command, cwd=ROOT, capture_output=True, text=True,
                                env={**self.env, **env})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout

    def value(self, output, name):
        match = re.search(rf"^  {name}\s+(.+?)  \((.+)\)$", output, re.MULTILINE)
        self.assertIsNotNone(match, f"{name} missing from {output}")
        return match.groups()

    def test_percent_utilization_and_case_boundaries(self):
        for platform, frontend in (("asap7_3D", "30"), ("nangate45_3D", "50")):
            case = f"{platform}/bp_quad"
            two_d = self.make(case, config="config2d.mk")
            three_d = self.make(case)
            self.assertEqual(self.value(two_d, "CORE_UTILIZATION"), (frontend, "design"))
            self.assertEqual(self.value(three_d, "CORE_UTILIZATION"), ("45", "design"))
            self.assertEqual(self.value(two_d, "RESYNTH_TIMING_RECOVER"), ("0", "Makefile"))
            self.assertNotIn("RESYNTH_TIMING_RECOVER", three_d)
        self.assertEqual(list(self.work.iterdir()), [])

    def test_openroad_net_scope_matches_stage_resolution(self):
        case = "asap7_3D/gcd"
        default = self.make(case)
        self.assertEqual(self.value(default, "TIER_ALLOW_NET"), ("active tier", "stage default"))
        self.assertEqual(self.value(default, "PIN3D_ALLOW_NET_FLOW")[0], "on")
        fixed = self.make(case, "TIER_ALLOW_NET=upper-only")
        self.assertEqual(self.value(fixed, "TIER_ALLOW_NET"), ("upper-only", "command line"))
        disabled = self.make(case, "TIER_ALLOW_NET=upper-only", PIN3D_ALLOW_NET_FLOW="off")
        self.assertEqual(self.value(disabled, "TIER_ALLOW_NET"), ("all", "PIN3D_ALLOW_NET_FLOW"))

    def test_caller_precedence_and_cts_limits(self):
        case = "asap7_3D/bp_quad"
        out = self.make(case, CORE_UTILIZATION="49")
        self.assertEqual(self.value(out, "CORE_UTILIZATION"), ("49", "environment"))
        self.assertEqual(self.value(out, "PIN3D_CTS_DPL_MAX_DISPLACEMENT"), ("100 100", "design"))
        out = self.make(case, "CORE_UTILIZATION=47", CORE_UTILIZATION="49",
                        PIN3D_DPL_MAX_DISPLACEMENT="60 80")
        self.assertEqual(self.value(out, "CORE_UTILIZATION"), ("47", "command line"))
        for key in ("PIN3D_DPL_MAX_DISPLACEMENT_UPPER", "PIN3D_CTS_DPL_MAX_DISPLACEMENT"):
            self.assertEqual(self.value(out, key), ("60 80", "PIN3D_DPL_MAX_DISPLACEMENT"))

    def test_gp_options_and_partition_rc(self):
        case = "nangate45_3D/gcd"
        default = self.make(case)
        self.assertEqual(self.value(default, "PIN3D_GP_PENALTY"), ("auto", "Makefile"))
        self.assertEqual(self.value(default, "PIN3D_GP_TIMING_DRIVEN"), ("1", "Makefile"))
        override = self.make(case, "PIN3D_GP_PENALTY=0.12", PIN3D_GP_PENALTY="0.08",
                             PIN3D_GP_TIMING_DRIVEN="0", GLOBAL_PLACE_ARGS="-bin_grid_count 64")
        self.assertEqual(self.value(override, "PIN3D_GP_PENALTY"), ("0.12", "command line"))
        self.assertIn("timing_driven=0 penalty=0.12", override)
        self.assertIn("extra_args={-bin_grid_count 64}", override)
        for platform, script in (("nangate45_3D", "stack_rc.tcl"), ("nangate45", "setRC.tcl")):
            frontend = self.make(case, config="config2d.mk", WORK_PLATFORM=platform)
            self.assertTrue(self.value(frontend, "SET_RC_TCL")[0].endswith("/" + script))
            self.assertNotIn("PIN3D_GP_PENALTY", frontend)
        custom = self.make(case, config="config2d.mk", WORK_PLATFORM="nangate45_3D",
                           SET_RC_TCL="custom.tcl")
        self.assertEqual(self.value(custom, "SET_RC_TCL"), ("custom.tcl", "environment"))

    def test_gp_preflight_protects_the_previous_checkpoint(self):
        case = "asap7_3D/gcd"
        cmd = ["make", "-s", f"DESIGN_CONFIG=designs/{case}/config.mk",
               f"RESULTS_DIR={self.work}", "ORD_PARTITION_INPUT=seed", "OPENROAD_EXE=false"]
        (self.work / "3_global_place.def").write_text("previous")
        (self.work / "seed.def").write_text("placed DEF")
        self.make(case, target="ord-check-global-place", ORD_PARTITION_INPUT="seed",
                  RESULTS_DIR=str(self.work), DESIGN_OPT_CAP_MARGIN="unused")
        self.make(case, target="ord-check-design-opt", PIN3D_GP_PENALTY="unused",
                  SETUP_SLACK_MARGIN="0.03", DESIGN_OPT_SETUP_MARGIN_PCT="",
                  DESIGN_OPT_POST_SETUP_MARGIN_PCT="")
        for marker in ("seed.odb", "seed.odb.stale", "seed.incomplete"):
            with self.subTest(marker=marker):
                path = self.work / marker
                path.touch()
                result = subprocess.run([*cmd, "ord-global-place"], cwd=ROOT, env=self.env,
                                        capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(str(self.work / "seed"), result.stderr)
                self.assertFalse((self.work / "3_global_place.incomplete").exists())
                self.assertEqual((self.work / "3_global_place.def").read_text(), "previous")
                path.unlink()

    def test_design_opt_active_settings_and_override_sources(self):
        case = "nangate45_3D/swerv_wrapper"
        default = self.make(case)
        for key, expected in (("REMOVE_BUFFERS", "0"), ("CAP_MARGIN", "25"), ("SLEW_MARGIN", "25"),
                              ("SETUP_MARGIN_PCT", "4.0"), ("RECOVER_POWER", "0")):
            self.assertEqual(self.value(default, "DESIGN_OPT_" + key), (expected, "Makefile"))
        for key in ("INIT_CAP_MARGIN", "INIT_SLEW_MARGIN", "POST_SETUP_MARGIN_PCT", "RECOVER_POWER_ITERS"):
            self.assertNotIn("DESIGN_OPT_" + key, default)
        frontend = self.make(case, config="config2d.mk", DESIGN_OPT_REMOVE_BUFFERS="bad")
        self.assertNotIn("DESIGN_OPT_REMOVE_BUFFERS", frontend)

        power = self.make(case, "DESIGN_OPT_RECOVER_POWER=100", "DESIGN_OPT_INIT_CAP_MARGIN=9",
                          DESIGN_OPT_CAP_MARGIN="12")
        self.assertEqual(self.value(power, "DESIGN_OPT_INIT_CAP_MARGIN"), ("9", "command line"))
        self.assertEqual(self.value(power, "DESIGN_OPT_INIT_SLEW_MARGIN"), ("10", "Makefile"))
        self.assertEqual(self.value(power, "DESIGN_OPT_CAP_MARGIN"), ("12", "environment"))
        self.assertEqual(self.value(power, "DESIGN_OPT_POST_SETUP_MARGIN_PCT")[0], "0.8")
        self.assertEqual(self.value(power, "DESIGN_OPT_RECOVER_POWER_ITERS")[0], "2")

        absolute = self.make(case, "DESIGN_OPT_RECOVER_POWER=50", "SETUP_SLACK_MARGIN=0",
                             "REPAIR_DESIGN_ARGS=-sl 8 -slew_margin 0", SLEW_MARGIN="2", CAP_MARGIN="5")
        for prefix in ("DESIGN_OPT_", "DESIGN_OPT_INIT_"):
            self.assertEqual(self.value(absolute, prefix + "CAP_MARGIN"), ("5", "CAP_MARGIN from environment"))
            self.assertEqual(self.value(absolute, prefix + "SLEW_MARGIN"),
                             ("0", "REPAIR_DESIGN_ARGS from command line"))
        self.assertEqual(self.value(absolute, "SETUP_SLACK_MARGIN"), ("0", "command line"))
        self.assertNotIn("SETUP_MARGIN_PCT", absolute)
        skipped = self.make(case, "SKIP_DESIGN_OPT_REPAIR_TIMING=1", DESIGN_OPT_RECOVER_POWER="100")
        self.assertNotIn("DESIGN_OPT_RECOVER_POWER", skipped)
        self.assertNotIn("DESIGN_OPT_INIT_", skipped)
        self.assertEqual(self.value(skipped, "DESIGN_OPT_CAP_MARGIN")[0], "25")
        self.assertEqual(list(self.work.iterdir()), [])

    def test_design_opt_repair_commands_follow_report(self):
        case = "nangate45_3D/swerv_wrapper"
        # Give the resolver the real stage environment, without loading a database.
        script = self.work / "probe.tcl"
        script.write_text("""
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/design_opt_options.tcl
set opt [pin3d_design_opt_options]
pin3d_log_design_opt_options $opt
puts "first [dict get $opt init_repair_args]"
puts "last [dict get $opt post_repair_args]"
""")
        stub = self.work / "openroad"
        stub.write_text(f'#!/bin/sh\nexec tclsh "{script}"\n')
        stub.chmod(0o755)
        opts = dict(CAP_MARGIN="17", DESIGN_OPT_RECOVER_POWER="60", DESIGN_OPT_INIT_SLEW_MARGIN="7",
                    REPAIR_DESIGN_ARGS="-max_utilization 75 -cap 10 -c 0", SETUP_SLACK_MARGIN="0.03")
        report = self.make(case, **opts)
        # The stub only prints options; it never writes a checkpoint or an STA sample.
        actual = self.make(case, target="ord-design-opt", OPENROAD_EXE=str(stub),
                           WRITE_CHECKPOINT_MANIFEST="0", WRITE_STAGE_METRICS="0", **opts)
        self.assertIn("design_opt effective", actual)
        self.assertIn("setup_margin=0.03", actual)
        for name, prefix in (("first", "DESIGN_OPT_INIT_"), ("last", "DESIGN_OPT_")):
            cap = self.value(report, prefix + "CAP_MARGIN")[0]
            slew = self.value(report, prefix + "SLEW_MARGIN")[0]
            self.assertEqual(cap, "0")
            self.assertEqual(slew, "7" if name == "first" else "25")
            self.assertIn(f"{name} -verbose -max_utilization 75 -cap_margin {cap} -slew_margin {slew}",
                          actual.splitlines())

    def test_design_opt_bad_inputs_fail_before_writes(self):
        command = ["make", "-s", "DESIGN_CONFIG=designs/nangate45_3D/swerv_wrapper/config.mk",
                   "OPENROAD_EXE=false"]
        bad = (("DESIGN_OPT_REMOVE_BUFFERS", "2"), ("DESIGN_OPT_REMOVE_BUFFERS", "flase"),
               ("DESIGN_OPT_CAP_MARGIN", "abc"), ("DESIGN_OPT_SLEW_MARGIN", "-1"),
               ("DESIGN_OPT_INIT_CAP_MARGIN", "100"), ("DESIGN_OPT_INIT_SLEW_MARGIN", "NaN"),
               ("DESIGN_OPT_SETUP_MARGIN_PCT", "Inf"), ("DESIGN_OPT_POST_SETUP_MARGIN_PCT", "-0.1"),
               ("DESIGN_OPT_RECOVER_POWER", "101"), ("DESIGN_OPT_RECOVER_POWER", "-1"),
               ("DESIGN_OPT_RECOVER_POWER_ITERS", "0"), ("DESIGN_OPT_RECOVER_POWER_ITERS", "1.5"),
               ("CAP_MARGIN", "1e999"), ("SLEW_MARGIN", "-1"), ("TNS_END_PERCENT", "100.1"),
               ("SETUP_SLACK_MARGIN", "invalid"), ("REPAIR_DESIGN_ARGS", "-cap"),
               ("REPAIR_DESIGN_ARGS", "-slew Inf"), ("DESIGN_OPT_DPL_ARGS", "{"))
        for key, value in bad:
            with self.subTest(key=key, value=value):
                result = subprocess.run([*command, f"{key}={value}", "ord-show-config"], cwd=ROOT,
                                        env=self.env, capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(key, result.stderr)
        for target in ("ord-design-opt", "ord-placement", "ord-3d-flow"):
            result = subprocess.run([*command, "DESIGN_OPT_RECOVER_POWER=100",
                                     "DESIGN_OPT_RECOVER_POWER_ITERS=0", target], cwd=ROOT,
                                    env=self.env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("DESIGN_OPT_RECOVER_POWER_ITERS", result.stderr)
        self.assertEqual(list(self.work.iterdir()), [])

    def test_shared_timing_driven_routing(self):
        case = "nangate45_3D/gcd"
        key = "TIMING_DRIVEN_ROUTING"
        for flow, target in (("openroad", "ord-show-config"), ("cadence", "cds-show-config")):
            for config in ("config2d.mk", "config.mk"):
                options = dict(config=config, target=target, USE_FLOW=flow)
                default = self.make(case, **options)
                disabled = self.make(case, f"{key}=0", **options)
                self.assertEqual(self.value(default, key), ("1", "Makefile"))
                self.assertEqual(self.value(disabled, key), ("0", "command line"))
                if flow == "openroad":
                    self.assertIn("-resistance_aware", default)
                    self.assertNotIn("-resistance_aware", disabled)

    def test_platform_grid_with_route_overrides(self):
        case = "asap7_3D/gcd"
        args = "-allow_congestion -grid_origin {0 0}"
        for output in (self.make(case, f"GLOBAL_ROUTE_ARGS={args}"),
                       self.make(case, GLOBAL_ROUTE_ARGS=args)):
            self.assertEqual(self.value(output, "GLOBAL_ROUTE_ARGS")[0], f"{args} -gcell_size 1.1")
        out = self.make(case, f"GLOBAL_ROUTE_ARGS={args} -gcell_size 2")
        self.assertEqual(self.value(out, "GLOBAL_ROUTE_ARGS")[0], f"{args} -gcell_size 2")
        out = self.make("nangate45_3D/gcd", GLOBAL_ROUTE_ARGS=args)
        self.assertEqual(self.value(out, "GLOBAL_ROUTE_ARGS")[0], args)

    def test_partition_plan_is_shared_by_both_flows(self):
        for flow, target in (("openroad", "ord-show-config"), ("cadence", "cds-show-config")):
            defaults = self.make("nangate45_3D/gcd", "NUM_CORES=8",
                                 config="config2d.mk", target=target, USE_FLOW=flow)
            self.assertEqual(self.value(defaults, "PAR_JOBS"), ("2", "Makefile"))
            self.assertIn("11 points, one solve per point, seed 1, 2 OpenROAD process(es), 4 thread(s) each", defaults)
            out = self.make("nangate45_3D/gcd", "PAR_SEED=3", "PAR_BAL_ITERATION=11",
                            "PAR_SEEDS_PER_POINT=4", "PAR_JOBS=4", "NUM_CORES=8",
                            config="config2d.mk", target=target, USE_FLOW=flow)
            self.assertEqual(self.value(out, "PAR_JOBS"), ("4", "command line"))
            self.assertNotIn("PAR_SEEDS_PER_POINT", out)
            self.assertIn("11 points, one solve per point, seed 3, 4 OpenROAD process(es), 2 thread(s) each", out)

    def test_destination_geometry_is_shared_without_changing_the_2d_view(self):
        for stack, width, spacing, pitch in (("asap7_3D", "0.032", "0.968", "1.0"),
                                             ("nangate45_3D", "0.8", "0.2", "1.0"),
                                             ("asap7_nangate45_3D", "0.032", "1.568", "1.6")):
            case = f"{stack}/gcd"
            front = self.make(case, config="config2d.mk")
            back = self.make(case)
            for output in (front, back):
                self.assertEqual(self.value(output, "HB_LAYER_WIDTH_UM"), (width, "platform"))
                self.assertEqual(self.value(output, "HB_LAYER_SPACING_UM"), (spacing, "platform"))
                self.assertEqual(self.value(output, "HB_PITCH_UM")[0], pitch)
                self.assertTrue(self.value(output, "PARTITION_TECH_FILE")[0].endswith(f"/{stack}/partition.mk"))
            self.assertIn(f"/{stack[:-3]}/", self.value(front, "TECH_LEF")[0])
            self.assertIn(f"/{stack}/", self.value(back, "TECH_LEF")[0])
            self.assertEqual(self.value(front, "TECH_LEF")[1], "platform")
            self.assertEqual(self.value(back, "PIN3D_REQUIRE_RCX_LAYER_MATCH")[0], "1")
        self.assertEqual(self.value(front, "PAR_SCALE_FACTOR"), ("0.08 0.92", "platform"))
        self.assertEqual(self.value(front, "PAR_BB_DELTA_HI")[0], "0.06")
        self.assertTrue(self.value(front, "FASTROUTE_TCL")[0].endswith("/nangate45/fastroute.tcl"))
        out = self.make(case, "HB_LAYER_SPACING_UM=0.968", config="config2d.mk",
                        HB_LAYER_SPACING_UM="0.5", PAR_SCALE_FACTOR="", PAR_SEED="7")
        self.assertEqual(self.value(out, "HB_PITCH_UM")[0], "1.0")
        self.assertEqual(self.value(out, "HB_LAYER_SPACING_UM")[1], "command line")
        self.assertEqual(self.value(out, "PAR_SEED"), ("7", "environment"))
        self.assertIn("UB sweep", out)
        self.assertEqual(self.value(out, "TECH_LEF"), self.value(front, "TECH_LEF"))

    def test_direct_make_and_show_config_select_the_same_view(self):
        self.env.pop("USE_FLOW")
        stub = self.work / "openroad"
        stub.write_text('#!/bin/bash\nprintf "VIEW %s %s %s %s %s\\n" "$USE_FLOW" "$TECH_LEF" '
                        '"$SET_RC_TCL" "$MAKE_TRACKS" "$RCX_RULES"\n')
        stub.chmod(0o755)
        for stack in ("asap7_3D", "nangate45_3D", "asap7_nangate45_3D"):
            case = f"{stack}/gcd"
            shown = self.make(case)
            keys = ("USE_FLOW", "TECH_LEF", "SET_RC_TCL", "MAKE_TRACKS", "RCX_RULES")
            expected = " ".join(self.value(shown, key)[0] for key in keys)
            self.assertTrue(expected.startswith("openroad "))
            run = self.make(case, target="ord-3d-floorplan", OPENROAD_EXE=str(stub))
            self.assertIn("VIEW " + expected, run)
            custom = self.make(case, "RCX_RULES=custom.rules")
            self.assertEqual(self.value(custom, "RCX_RULES"), ("custom.rules", "command line"))

    def test_3d_routing_layers_match_tracks_and_rc(self):
        stacks = {"asap7_3D": 15, "asap7_nangate45_3D": 16, "nangate45_3D": 19}
        probe = """
            proc make_tracks {layer args} {puts "track $layer"}
            proc set_layer_rc {kind layer args} {
                if {$kind eq "-layer"} {puts "rc $layer"}
            }
            proc set_wire_rc {args} {}
            if {[catch {
                source $::env(MAKE_TRACKS)
                source $::env(SET_RC_TCL)
            } message]} {puts stderr $message; exit 1}
        """
        for platform, count in stacks.items():
            with self.subTest(platform=platform):
                case = f"{platform}/gcd"
                config = self.make(case)
                cds = self.make(case, target="cds-show-config", USE_FLOW="cadence")
                tech = ROOT / "platforms" / platform / "lef" / f"{platform}.lef"
                for view in (config, cds):
                    self.assertEqual(ROOT / self.value(view, "TECH_LEF")[0], tech)
                if platform == "asap7_nangate45_3D":
                    self.assertEqual(self.value(config, "MAX_ROUTING_LAYER")[0], "M2_m")
                routing = re.compile(r"^LAYER\s+(\S+)\s+TYPE\s+ROUTING\b", re.MULTILINE)
                layers = routing.findall(tech.read_text())
                self.assertEqual(len(layers), count)
                rules = ROOT / self.value(config, "RCX_RULES")[0]
                self.assertRegex(rules.read_text(), rf"(?m)^LayerCount\s+{count}\b")
                paths = {key: self.value(config, key)[0] for key in ("MAKE_TRACKS", "SET_RC_TCL")}
                run = subprocess.run(["tclsh"], cwd=ROOT, input=probe, text=True,
                                     capture_output=True, env={**self.env, **paths})
                self.assertEqual(run.returncode, 0, run.stderr)
                for kind in ("track", "rc"):
                    names = re.findall(rf"(?m)^{kind} (\S+)$", run.stdout)
                    self.assertEqual(set(names), set(layers), kind)

    def test_asap7_bond_tracks_and_clock_rc(self):
        case = "asap7_3D/gcd"
        cds = self.make(case, target="cds-show-config", USE_FLOW="cadence")
        self.assertEqual(self.value(cds, "CDS_RDL_LAYERS")[0], "HBM_B HBM_T")
        # ord-cts-3d reads the file itself when detecting Elmore parameters.
        rc = ROOT / self.value(self.make(case), "SET_RC_TCL")[0]
        self.assertRegex(rc.read_text(), r"(?m)^set_wire_rc\s+-clock\s+-resistance\s+\S+\s+-capacitance\s+\S+")

    def test_public_pin_access_defaults(self):
        tech = ROOT / self.value(self.make("nangate45_3D/gcd"), "TECH_LEF")[0]
        defaults = re.findall(r"(?m)^VIA (via1(?:_m)?_\d+)\s+DEFAULT\b", tech.read_text())
        self.assertCountEqual(defaults, [f"{via}_{i}" for via in ("via1", "via1_m") for i in range(9)])
        cds = self.make("nangate45_3D/gcd", target="cds-show-config", USE_FLOW="cadence")
        self.assertEqual(self.value(cds, "CDS_PIN_ACCESS")[0], "1")
        self.assertEqual(self.value(cds, "CDS_PIN_ACCESS_ITERATIONS")[0], "1")
        profile = ROOT / self.value(cds, "CDS_PIN_ACCESS_PROFILE")[0]
        self.assertTrue(profile.is_file())
        asap = self.make("asap7_3D/gcd", target="cds-show-config", USE_FLOW="cadence")
        self.assertEqual(self.value(asap, "CDS_PIN_ACCESS")[0], "1")
        self.assertEqual(self.value(asap, "CDS_PIN_ACCESS_ITERATIONS")[0], "1")
        self.assertTrue((ROOT / self.value(asap, "CDS_PIN_ACCESS_PROFILE")[0]).is_file())
        mixed = self.make("asap7_nangate45_3D/gcd", target="cds-show-config", USE_FLOW="cadence")
        self.assertEqual(self.value(mixed, "CDS_PIN_ACCESS")[0], "1")
        self.assertTrue((ROOT / self.value(mixed, "CDS_PIN_ACCESS_PROFILE")[0]).is_file())
        off = self.make("nangate45_3D/gcd", "CDS_PIN_ACCESS=0",
                        target="cds-show-config", USE_FLOW="cadence")
        self.assertEqual(self.value(off, "CDS_PIN_ACCESS")[0], "0")
        for invalid in ("CDS_PIN_ACCESS_PROFILE=", "CDS_PIN_ACCESS_PROFILE=does-not-exist.json"):
            result = subprocess.run(
                ["make", "-s", "DESIGN_CONFIG=designs/asap7_nangate45_3D/gcd/config.mk", invalid,
                 "cds-show-config"], cwd=ROOT, env={**self.env, "USE_FLOW": "cadence"},
                text=True, capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("requires a readable CDS_PIN_ACCESS_PROFILE", result.stderr)
        env = self.make("asap7_nangate45_3D/gcd", "CDS_PIN_ACCESS_PROFILE=", CDS_PIN_ACCESS="0",
                        target="cds-show-config", USE_FLOW="cadence")
        self.assertEqual(self.value(env, "CDS_PIN_ACCESS")[0], "0")

    def test_repair_legacy_and_parent_precedence(self):
        case = "nangate45_3D/gcd"
        self.assertEqual(self.value(self.make(case), "SKIP_GRT_REPAIR"), ("1", "design"))
        out = self.make(case, SKIP_INCREMENTAL_REPAIR="off")
        self.assertEqual(self.value(out, "SKIP_GRT_REPAIR"), ("0", "SKIP_INCREMENTAL_REPAIR"))
        out = self.make(case, "SKIP_GRT_REPAIR=0", SKIP_INCREMENTAL_REPAIR="on",
                        SKIP_GRT_REPAIR_TIMING="1", SKIP_GRT_REPAIR_HOLD="0",
                        OPENROAD_OPT_LG_ENABLE_REPAIR_DESIGN="off")
        self.assertEqual(self.value(out, "SKIP_GRT_REPAIR"), ("0", "command line"))
        self.assertEqual(self.value(out, "SKIP_GRT_REPAIR_HOLD"), ("1", "SKIP_GRT_REPAIR_TIMING"))
        self.assertEqual(self.value(out, "SKIP_DESIGN_OPT_REPAIR_DESIGN")[0], "1")

    def test_cadence_2d_opt_uses_one_repair_switch(self):
        def config(*args):
            return self.make("nangate45_3D/gcd", *args, USE_FLOW="cadence",
                             config="config2d.mk", target="cds-show-config")

        skip = "SKIP_CDS_2D_OPT_REPAIR"
        place = "CDS_2D_OPT_PLACE_ARGS"
        legacy = ("SKIP_CDS_PREPLACE_REPAIR=1", "CDS_PREPLACE_ARGS=-legacy")
        self.assertEqual(self.value(config(), skip)[0], "0")
        old = config(*legacy)
        self.assertEqual(self.value(old, skip)[0], "1")
        self.assertEqual(self.value(old, place)[0], "-legacy")
        new = config(*legacy, f"{skip}=0", f"{place}=-new")
        self.assertEqual(self.value(new, skip), ("0", "command line"))
        self.assertEqual(self.value(new, place), ("-new", "command line"))
        self.assertNotIn("REPAIR_TIE_FANOUT", new)

    def test_cts_retry_cannot_release_an_old_route_input(self):
        results = self.work / "results"
        results.mkdir()
        for stem in ("4_0_cts_owner_tree", "4_1_cts_receive_opt", "4_cts"):
            (results / f"{stem}.def").write_text("from an older run")
        for target, expected in (
            ("cds-cts-owner-tree", "did not publish 4_0_cts_owner_tree"),
            ("cds-cts-receive-opt", "needs a complete 4_0_cts_owner_tree"),
            ("cds-cts-finalize", "needs a complete 4_1_cts_receive_opt"),
            ("cds-route", "needs a complete 4_cts"),
            ("cds-route-only", "needs a complete 4_cts"),
        ):
            result = subprocess.run(
                ["make", "-s", "DESIGN_CONFIG=designs/asap7_3D/gcd/config.mk",
                 f"RESULTS_DIR={results}", "INNOVUS_CMD=true", target],
                cwd=ROOT, env={**self.env, "USE_FLOW": "cadence"}, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(expected, result.stderr)

    def test_route_retry_cannot_publish_prior_eco_or_bypass_pin_access(self):
        results = self.work / "results"
        results.mkdir()
        (results / "5_1_postroute_receive.def").write_text("old receive")
        for target, pa, expected in (
            ("cds-tiered-postroute-eco", 1, "Use cds-route for Layer-Flip"),
            ("cds-route-only", 0, "did not publish 5_0_route"),
            ("cds-postroute-receive", 0, "needs a complete 5_0_route"),
            ("cds-postroute-owner", 0, "needs a complete 5_1_postroute_receive"),
            ("cds-postroute-finalize", 0, "needs a complete 5_2_postroute_owner"),
            ("cds-restore", 0, "Rerun cds-route"),
        ):
            result = subprocess.run(
                ["make", "-s", "DESIGN_CONFIG=designs/asap7_3D/gcd/config.mk",
                 f"RESULTS_DIR={results}", f"CDS_PIN_ACCESS={pa}", "INNOVUS_CMD=true", target],
                cwd=ROOT, env={**self.env, "USE_FLOW": "cadence"}, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(expected, result.stderr)

    def test_incomplete_placement_blocks_both_engines_on_retry(self):
        results = self.work / "results"
        results.mkdir()
        for stem in ("3_place_init", "3_legalize", "3_place"):
            (results / f"{stem}.def").write_text("old result")
        command = ["make", "-s", "DESIGN_CONFIG=designs/asap7_3D/gcd/config.mk",
                   f"RESULTS_DIR={results}", "OPENROAD_CMD=false"]

        def run(target, tool="true", ok=False):
            flow = "cadence" if target.startswith("cds-") else "openroad"
            run = subprocess.run([*command, f"INNOVUS_CMD={tool}", target], cwd=ROOT,
                                 env={**self.env, "USE_FLOW": flow}, capture_output=True, text=True)
            self.assertEqual(run.returncode == 0, ok, run.stdout + run.stderr)
            return run.stdout + run.stderr

        # An empty tool run exits cleanly without producing the Tcl completion line.
        self.assertIn("did not publish 3_legalize", run("cds-global-place-rounds"))
        for target in ("cds-design-opt", "ord-design-opt"):
            self.assertIn("needs a complete 3_legalize", run(target))
        for target in ("cds-cts-owner-tree", "ord-cts"):
            self.assertIn("needs a complete 3_place", run(target))
        publisher = self.work / "innovus"
        publisher.write_text("#!/bin/sh\necho CDS_PLACEMENT_COMPLETE 3_legalize\n")
        publisher.chmod(0o755)
        run("cds-global-place-rounds", publisher, ok=True)
        self.assertFalse((results / "3_legalize.incomplete").exists())
        self.assertTrue((results / "3_place.incomplete").exists())

    def test_cadence_auto_via_policy(self):
        key = "CDS_ROUTE_USE_AUTO_VIA"
        def inspect(case, **options):
            return self.value(self.make(case, USE_FLOW="cadence", target="cds-show-config",
                                        **options), key)
        self.assertEqual(inspect("nangate45_3D/gcd"), ("0", "platform"))
        self.assertEqual(inspect("nangate45_3D/gcd", **{key: "1"}), ("1", "environment"))
        self.assertEqual(inspect("asap7_3D/gcd")[0], "1")
        self.assertEqual(inspect("asap7_nangate45_3D/gcd")[0], "1")

    def test_cadence_process_defaults_and_overrides(self):
        def report(*args, **options):
            return self.make("asap7_3D/gcd", *args, USE_FLOW="cadence",
                             target="cds-show-config", **options)

        lef = report()
        self.assertEqual(self.value(lef, "PROCESS")[0], "7")
        self.assertEqual(self.value(lef, "CDS_RC_MODE")[0], "lef")
        self.assertEqual(self.value(lef, "CDS_PROCESS_NODE")[0], "45")
        self.assertEqual(self.value(lef, "CDS_DRC_NODE")[0], "N7")
        self.assertEqual(self.value(lef, "PIN3D_ALLOW_NET_FLOW")[0], "on")
        self.assertEqual(self.value(lef, "TIER_ALLOW_NET")[0], "active tier")
        for key in ("SKIP_CDS_CTS_OWNER_REPAIR", "SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS",
                    "SKIP_CDS_CTS_RECEIVE_REPAIR"):
            self.assertEqual(self.value(lef, key)[0], "0")
        standalone = report(CDS_CTS_ARGS="-cts")
        self.assertEqual(self.value(standalone, "SKIP_CDS_CTS_OWNER_REPAIR"), ("1", "CDS_CTS_ARGS"))
        self.assertEqual(self.value(standalone, "SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS")[0], "1")
        self.assertEqual(self.value(standalone, "SKIP_CDS_CTS_RECEIVE_REPAIR")[0], "0")
        owner_off = report(SKIP_CDS_CTS_OWNER_REPAIR="1", SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS="0")
        self.assertEqual(self.value(owner_off, "SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS"),
                         ("1", "SKIP_CDS_CTS_OWNER_REPAIR"))
        overrides = report(PIN3D_ALLOW_NET_FLOW="off", FLOW_DEFAULT_NUM_CORES="9")
        self.assertEqual(self.value(overrides, "TIER_ALLOW_NET"), ("all", "PIN3D_ALLOW_NET_FLOW"))
        self.assertEqual(self.value(overrides, "NUM_CORES")[0], "9")
        threads = report(NUM_CORES="3", FLOW_DEFAULT_NUM_CORES="9")
        self.assertEqual(self.value(threads, "NUM_CORES"), ("3", "environment"))
        qrc = report(QRC_FILE="valid.tch")
        self.assertEqual(self.value(qrc, "CDS_RC_MODE")[0], "qrc")
        self.assertEqual(self.value(qrc, "CDS_PROCESS_NODE")[0], "7")
        case = report("CDS_PROCESS_NODE=65", SKIP_CDS_DESIGN_OPT_REPAIR="1")
        self.assertEqual(self.value(case, "CDS_PROCESS_NODE"), ("65", "command line"))
        self.assertEqual(self.value(case, "SKIP_CDS_DESIGN_OPT_REPAIR_DESIGN"),
                         ("1", "SKIP_CDS_DESIGN_OPT_REPAIR"))
        self.assertEqual(list(self.work.iterdir()), [])

    def test_cadence_process_and_library_paths(self):
        probe = self.work / "check.tcl"
        probe.write_text(r"""
proc set_db {option value} {
  if {$option eq "init_lib_search_path"} { set ::paths $value }
}
# Like Innovus, changing -process alone does not clear -node.
set current [dict create -process 90 -node unspecified]
proc getDesignMode {key} { return [dict get $::current $key] }
proc setDesignMode {args} {
  set ::current [dict merge $::current $args]
  lappend ::modes $::current
}
proc verify_drc {args} {
  if {$::current ne $::expected} { error "wrong DRC settings $::current" }
  if {$::fail} { error "simulated DRC error" }
  set fp [open [lindex $args end] w]
  puts $fp $::summary
  close $fp
}
set ::env(LIB_DIR) {lib1 lib1 lib2}
set ::env(LEF_DIR) lef
set ::env(PROCESS) 7
set ::env(CDS_RC_MODE) lef
source $::env(CADENCE_SCRIPTS_DIR)/lib_setup.tcl
source $::env(CADENCE_SCRIPTS_DIR)/extract_report.tcl
source $::env(CADENCE_SCRIPTS_DIR)/pin_access/db_audit.tcl
if {$paths ne {lib1 lib2 lef}} { error "unexpanded search paths: $paths" }
set runtime {-process 45 -node unspecified}
if {$current ne $runtime} { error "LEF runtime: $current" }
set expected {-process 7 -node N7}
set fail 1
if {![catch {extract_drc ignored} why] || $why ne "simulated DRC error"} { error $why }
if {$current ne $runtime} { error "sticky DRC state after failure: $current" }
set fail 0
set summary "Total Violations : 23 Viols."
if {[extract_drc check.rpt] != 23 || $current ne $runtime} { error "bad count or state" }
set ::env(PROCESS) 28
set expected {-process 28 -node unspecified}
set summary "No DRC violations were found"
set modes {}
pa_drc test
if {$modes ne [list $expected $runtime $expected $runtime]} { error "PA scope: $modes" }
set ::env(CDS_PROCESS_NODE) 65
cds_set_runtime_process
set summary "truncated"
if {![catch {extract_drc check.rpt} why] || ![string match "Missing DRC summary*" $why]} {error $why}
if {$current ne {-process 65 -node unspecified}} { error "override ignored: $current" }
set ::env(CDS_PROCESS_NODE) invalid
if {![catch {cds_process_node}]} { error "invalid process accepted" }
""")
        result = subprocess.run(["tclsh", str(probe)], cwd=self.work, capture_output=True,
                                text=True, env=dict(self.env, CADENCE_SCRIPTS_DIR=str(ROOT / "scripts_cadence")))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_native_route_override_only_affects_native_target(self):
        # Capture the environment of the recursive Make process for GRT.
        stub = self.work / "openroad"
        stub.write_text("""#!/bin/bash
if [[ "${!#}" == */global_route.tcl ]]; then
    echo "grt_skip=${SKIP_GRT_REPAIR:-${SKIP_INCREMENTAL_REPAIR:-0}}"
fi
""")
        stub.chmod(0o755)
        def route(case, target, *options):
            output = self.make(f"nangate45_3D/{case}", *options, target=target, OPENROAD_EXE=str(stub),
                               WRITE_CHECKPOINT_MANIFEST="0", WRITE_STAGE_METRICS="0")
            return re.findall(r"grt_skip=(\d)", output)

        self.assertEqual(route("ibex", "ord-route"), ["0"])
        self.assertEqual(route("ibex", "ord-route-3d-cts"), ["1"])
        override = "CTS3D_SKIP_INCREMENTAL_REPAIR=0"
        self.assertEqual(route("gcd", "ord-route-3d-cts", override), ["0"])
        self.assertEqual(route("gcd", "ord-route", override), ["1"])
        self.assertEqual(route("gcd", "ord-route-3d-cts", override, "SKIP_GRT_REPAIR=1"), ["1"])
