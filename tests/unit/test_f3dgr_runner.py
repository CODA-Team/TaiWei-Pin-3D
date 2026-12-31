"""Publication and failure boundaries, independent of EDA executables."""
import importlib.util
import contextlib
import io
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts_3droute"))
spec = importlib.util.spec_from_file_location("run_f3dgr", ROOT / "scripts_3droute/run_f3dgr.py")
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class F3DGRRunnerTests(unittest.TestCase):
    def setUp(self):
        env = mock.patch.dict(os.environ)
        env.start()
        self.addCleanup(env.stop)
        for name in ("SKIP_GRT_REPAIR", "SKIP_INCREMENTAL_REPAIR", "F3DGR_METAL_SHARING", "F3DGR_INCREMENTAL", "F3DGR_REPAIR",
                     "F3DGR_MODE", "F3DGR_DRT_MODE", "ORFS_DIR", "OPENROAD_EXE", "OPENROAD_PYTHON_EXE",
                     "F3DGR_STACK_OPENROAD", "F3DGR_JOINT_OPENROAD", "F3DGR_FLUTE_DIR", "F3DGR_EXE",
                     "F3DGR_CHECK_OPENROAD", "F3DGR_TOP_GCELL_UM", "F3DGR_BOTTOM_GCELL_UM", "F3DGR_MAX_DRC"):
            os.environ.pop(name, None)
        tmp = tempfile.TemporaryDirectory(prefix="f3dgr boundary ")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.source, self.output, self.work = [self.root / n for n in ("input", "output", "private")]
        self.source.mkdir()
        fixture = ROOT / "tests/unit/fixtures/stage_exchange"
        for ext in ("def", "v", "sdc"):
            shutil.copyfile(fixture / f"3_legalize.{ext}", self.source / f"4_cts.{ext}")
        self.lef = self.root / "tech.lef"
        self.lef.write_text("fixture")
        self.profile = self.root / "profile.json"
        self.profile.write_text("{}")
        self.args = runner.arguments([
            "--f3dgr-mode", "fixed", "--input", str(self.source), "--output", str(self.output),
            "--work-dir", str(self.work), "--platform", "nangate45_3D", "--design", "tiny",
            "--lef", str(self.lef), "--profile", str(self.profile),
            "--rcx-rules", str(self.lef),
            "--flute-dir", str(self.root / "tables"),
            "--f3dgr-exe", sys.executable, "--openroad", sys.executable,
            "--openroad-python", sys.executable])
        self.commands = []
        self.command_paths = {}
        self.args.flute_dir.mkdir()
        for name in ("POST9.dat", "POWV9.dat"):
            (self.args.flute_dir / name).write_text("fixture")
        self.wrong_backend = False
        self.drc = 0
        self.fixed_geometry = True
        self.routed = True
        self.fail_step = None
        self.mutate_input = False
        self.checks = {"connectivity_unchanged": True, "masters_unchanged": True}

    def adapter(self, run, python_exe, name, **request):
        self.assertFalse((self.output / "5_route.def").exists())
        if name == "export":
            for file in ("merged_design.json", "sites.json"):
                (run.work / file).write_text("{}")
        elif name == "materialize":
            self.assertEqual(request["grt_engine"], "f3dgr")
            if request.get("drt_mode") == "stack":
                (run.work / "stack").mkdir()
                for f in ("hbt.lef", "route.guide", "input.def"):
                    (run.work / "stack" / f).write_text("fixture")
                return
            for die in ("bottom", "top"):
                (run.work / "dies" / die).mkdir(parents=True)
        elif name == "assemble":
            if self.args.f3dgr_drt_mode == "stack":
                self.assertEqual(request["stack_def"], str(self.work / "stack/routed.def"))
                self.assertTrue({"bottom_def", "top_def"}.isdisjoint(request))
            staged = Path(request["output_dir"])
            staged.mkdir()
            for ext in ("def", "v", "sdc"):
                shutil.copyfile(self.source / f"4_cts.{ext}", staged / f"5_route.{ext}")
            if self.mutate_input:
                (self.source / "4_cts.sdc").write_text("changed during routing")

    def command(self, run, name, argv, env=None):
        self.commands.append(name)
        self.command_paths[name] = argv[0]
        if name == self.fail_step:
            raise ValueError("tool failed")
        if name in ("f3dgr-bottom", "f3dgr-top"):
            return
        if name == "check-assembled":
            dest = run.work / "final-check"
            dest.mkdir()
            (dest / "status.json").write_text(json.dumps(dict(connected=True, drc_count=self.drc)))
        else:
            if name == "route-stack":
                die = run.work / "stack"
                self.assertEqual(env["PIN3D_DRT_BARRIER"], "M8,M6_m")
                (run.work / "logs/route-stack.log").write_text(self.stack_log)
            else:
                die = run.work / "dies" / name.removeprefix("route-")
                self.assertNotIn("PIN3D_DRT_BARRIER", env)
            (die / "routed.def").write_text("routed fixture")
            (die / "route_status.json").write_text(json.dumps(
                dict(design_is_routed=self.routed, drc_count=self.drc,
                     fixed_geometry_unchanged=self.fixed_geometry,
                     grt_engine="unexpected" if self.wrong_backend else "f3dgr",
                     grt_executed=False)))

    @staticmethod
    def fixed_engine(run, exe, flute, threads):
        folder = run.work / "engine"
        folder.mkdir()
        for die in ("bottom", "top"):
            run.command(f"f3dgr-{die}", [exe, flute, threads])
        for name in ("route_plan.json", "routed_design.json"):
            (folder / name).write_text("{}")

    def run_pipeline(self):
        with mock.patch.object(runner.Run, "adapter", autospec=True, side_effect=self.adapter), \
             mock.patch.object(runner.Run, "command", autospec=True, side_effect=self.command), \
             mock.patch("f3dgr.route_f3dgr", side_effect=self.fixed_engine), \
             mock.patch.object(runner, "check_handoff", return_value=self.checks):
            return runner.route(self.args)

    def assert_failed_closed(self, match):
        with self.assertRaisesRegex(ValueError, match):
            self.run_pipeline()
        self.assertEqual(list(self.output.iterdir()), [])
        self.assertEqual(json.loads((self.work / "run.json").read_text())["status"], "failed")

    def test_success_publishes_only_portable_triple_and_preserves_sdc(self):
        self.run_pipeline()
        self.assertEqual({p.name for p in self.output.iterdir()}, {f"5_route.{e}" for e in ("def", "v", "sdc")})
        self.assertEqual((self.output / "5_route.sdc").read_bytes(), (self.source / "4_cts.sdc").read_bytes())
        self.assertEqual(self.commands, ["f3dgr-bottom", "f3dgr-top", "route-bottom",
                                         "route-top", "check-assembled"])
        self.assertEqual(json.loads((self.work / "run.json").read_text())["status"], "complete")

    def test_engine_failure_does_not_fall_back_to_native(self):
        self.fail_step = "f3dgr-bottom"
        self.assert_failed_closed("tool failed")
        self.assertEqual(self.commands, ["f3dgr-bottom"])

    def test_check_tools_needs_real_dependencies_but_no_cts_or_output(self):
        self.args.check_tools = True
        self.args.f3dgr_exe = sys.executable
        self.args.flute_dir = self.root
        self.args.input = self.args.output = None
        with self.assertRaisesRegex(ValueError, "POST9.dat"):
            runner.route(self.args)
        for name in ("POST9.dat", "POWV9.dat"):
            (self.root / name).write_text("fixture")
        runner.route(self.args)
        self.assertFalse(self.work.exists())
        self.args.openroad_python = None
        with self.assertRaisesRegex(ValueError, "OPENROAD_PYTHON_EXE"):
            runner.route(self.args)

    def test_mixed_platform_defaults_to_joint_gr_and_split_drt(self):
        base = ["--check-tools", "--platform", "asap7_nangate45_3D"]
        args = runner.arguments(base)
        self.assertEqual((args.f3dgr_mode, args.f3dgr_drt_mode, args.f3dgr_repair,
                          args.f3dgr_incremental), ("joint", "split", 1, 0))
        self.assertTrue(runner.metal_sharing_enabled(args.f3dgr_mode))
        self.assertEqual(runner.arguments(base + ["--f3dgr-drt-mode", "stack"]).f3dgr_drt_mode, "stack")
        self.assertEqual(runner.arguments(["--check-tools", "--platform", "asap7_3D"]).f3dgr_drt_mode, "stack")

    def test_f3dgr_defaults_to_native_installation_and_resolved_openroad(self):
        base = ["--check-tools", "--platform", "nangate45_3D"]
        for flags in ([], ["--f3dgr-mode", "joint"]):
            joint = runner.arguments(base + flags)
            self.assertEqual((joint.f3dgr_mode, joint.f3dgr_drt_mode, joint.f3dgr_repair,
                              joint.f3dgr_incremental), ("joint", "stack", 1, 0))
            self.assertTrue(runner.metal_sharing_enabled(joint.f3dgr_mode))
        with mock.patch.dict(os.environ, SKIP_GRT_REPAIR="1"):
            self.assertEqual(runner.arguments(base).f3dgr_repair, 0)
        fixed = runner.arguments(base + ["--f3dgr-mode", "fixed"])
        self.assertEqual(fixed.f3dgr_repair, 0)
        self.assertEqual((fixed.f3dgr_mode, fixed.f3dgr_drt_mode), ("fixed", "split"))
        self.assertEqual(Path(fixed.f3dgr_exe),
                         (ROOT.parent / "ORFS-Research/tools/install/OpenROAD/bin/pin3d_f3dgr").resolve())
        self.assertEqual(fixed.flute_dir, (ROOT.parent / "ORFS-Research/tools/OpenROAD/src/3dgr/etc").resolve())
        orfs = self.root / "source tree"
        os.environ.update(ORFS_DIR=os.path.relpath(orfs), OPENROAD_EXE="/env/openroad")
        tables = orfs / "tools/OpenROAD/src/3dgr/etc"
        tables.mkdir(parents=True)
        for name in ("POST9.dat", "POWV9.dat"):
            (tables / name).write_text("fixture")
        binary = self.root / "native openroad"
        binary.write_bytes(b"::pin3d_joint_route\x00::pin3d_with_repair_rc\x00PIN3D_DRT_BARRIER_ACTIVE")
        binary.chmod(0o755)
        joint = base + ["--f3dgr-mode", "joint", "--f3dgr-drt-mode", "stack", "--f3dgr-repair", "1",
                        "--profile", str(self.profile), "--lef", str(self.lef), "--rcx-rules", str(self.lef)]
        for options, expected in (([], "/env/openroad"), (["--openroad", str(binary)], str(binary))):
            with self.subTest(options=options):
                args = runner.arguments(joint + options)
                self.assertEqual((args.f3dgr_joint_openroad, args.f3dgr_stack_openroad, args.openroad_python),
                                 (expected,) * 3)
                self.assertEqual(args.flute_dir, tables.resolve())
                self.assertEqual(Path(args.f3dgr_exe), (orfs / "tools/install/OpenROAD/bin/pin3d_f3dgr").resolve())
                if options:
                    runner.route(args)
                    binary.write_bytes(b"::pin3d_joint_route\x00::pin3d_with_repair_rc")
                    with self.assertRaisesRegex(ValueError, "routing barrier.*OpenROAD-Research.*src/3dgr"):
                        runner.route(args)

    def test_f3dgr_explicit_tool_and_table_overrides_win(self):
        os.environ.update(F3DGR_JOINT_OPENROAD="/env/joint", F3DGR_STACK_OPENROAD="/env/stack",
                          OPENROAD_PYTHON_EXE="/env/python", F3DGR_EXE="/env/fixed",
                          F3DGR_FLUTE_DIR="env tables")
        base = ["--check-tools", "--platform", "nangate45_3D",
                "--openroad", "/cli/openroad"]
        for options, source in (([], "env"), (["--f3dgr-joint-openroad", "/cli/joint",
                                               "--f3dgr-stack-openroad", "/cli/stack",
                                               "--openroad-python", "/cli/python",
                                               "--f3dgr-exe", "/cli/fixed", "--flute-dir", "cli tables"], "cli")):
            with self.subTest(source=source):
                args = runner.arguments(base + options)
                self.assertEqual(args.f3dgr_joint_openroad, f"/{source}/joint")
                self.assertEqual(args.f3dgr_stack_openroad, f"/{source}/stack")
                self.assertEqual(args.openroad_python, f"/{source}/python")
                self.assertEqual(args.f3dgr_exe, f"/{source}/fixed")
                self.assertEqual(args.flute_dir, Path(f"{source} tables").resolve())

    def test_guide_only_cannot_publish_or_bypass_zero_drc(self):
        common = ["--input", str(self.source), "--output", str(self.output),
                  "--platform", "nangate45_3D", "--flute-dir", str(self.root),
                  "--threads", "8", "--guides-only"]
        self.assertTrue(runner.arguments(common).guides_only)
        for option in (["--in-place"], ["--drc-report", "status.rpt"], ["--threads", "33"]):
            with self.subTest(option=option), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                runner.arguments(common + option)

    def test_sharing_switch_validation_precedes_check_tools(self):
        common = ["--check-tools", "--platform", "nangate45_3D",
                  "--flute-dir", str(self.root)]
        for mode, value in (("joint", "2"), ("joint", "true"), ("joint", ""), ("fixed", "1")):
            error = io.StringIO()
            with self.subTest(mode=mode, value=value), contextlib.redirect_stderr(error), \
                    mock.patch.dict(os.environ, {"F3DGR_METAL_SHARING": value}), self.assertRaises(SystemExit):
                runner.arguments(common + ["--f3dgr-mode", mode])
            self.assertIn("F3DGR_METAL_SHARING", error.getvalue())

    def test_f3dgr_uses_separate_checker_only_after_assembly(self):
        self.args.f3dgr_exe = sys.executable
        self.args.f3dgr_check_openroad = shutil.which("sh")
        self.args.flute_dir = self.root
        for name in ("POST9.dat", "POWV9.dat"):
            (self.root / name).write_text("fixture")

        self.run_pipeline()
        checker = str(Path(self.args.f3dgr_check_openroad).resolve())
        drt = str(Path(sys.executable).resolve())
        self.assertEqual(self.command_paths, {"f3dgr-bottom": drt, "f3dgr-top": drt,
                                              "route-bottom": drt, "route-top": drt, "check-assembled": checker})
        report = json.loads((self.work / "run.json").read_text())
        self.assertEqual(report["executable_sha256"][checker], runner.digest(checker))
        self.assertIs(report["routing_policy"]["metal_sharing"], False)

    @staticmethod
    def joint_plan(nets):
        return dict(metal_sharing=os.getenv("F3DGR_METAL_SHARING", "1") == "1",
                    sharing_nets=nets, added_hbts=2 * nets, mandatory_hbts=3, hbt_count=3 + 2 * nets)

    def joint_repair_args(self):
        self.args.f3dgr_mode = "joint"
        binary = self.root / "joint_openroad"
        binary.write_bytes(b"\x00::pin3d_with_repair_rc\x00")
        binary.chmod(0o755)
        self.args.f3dgr_joint_openroad = str(binary)
        self.args.f3dgr_repair = 1
        self.args.flute_dir = self.root
        for name in ("POST9.dat", "POWV9.dat"):
            (self.root / name).write_text("fixture")

    def stack_args(self):
        self.joint_repair_args()
        self.args.f3dgr_repair = 0
        self.args.f3dgr_drt_mode = "stack"
        self.stack_log = "PIN3D_DRT_BARRIER_ACTIVE M8,M6_m\n"
        binary = self.root / "stack_openroad"
        binary.write_text(self.stack_log)
        binary.chmod(0o755)
        self.args.f3dgr_stack_openroad = str(binary)
        self.profile.write_text(json.dumps({
            "bottom_layers": ["M1", "M8", "M9", "M10"], "top_layers": ["M6_m", "M1_m"],
            "bottom_access_stack": ["via8_0", "via9_0"]}))

        self.stack_plan = self.joint_plan(0)

        def engine(run, *_):
            run.metadata["planning"] = self.stack_plan
            folder = run.work / "engine"
            folder.mkdir()
            for name in ("route_plan.json", "routed_design.json"):
                (folder / name).write_text("{}")
        patch = mock.patch.dict(sys.modules, {"f3dgr_joint": mock.Mock(route_joint=engine)})
        patch.start()
        self.addCleanup(patch.stop)

    def test_stack_one_drt_and_independent_checker(self):
        self.stack_args()
        self.run_pipeline()
        self.assertEqual(self.commands, ["route-stack", "check-assembled"])
        self.assertEqual(self.command_paths["route-stack"], str(Path(self.args.f3dgr_stack_openroad).resolve()))
        self.assertNotEqual(self.command_paths["check-assembled"], self.command_paths["route-stack"])
        result = json.loads((self.work / "run.json").read_text())
        self.assertEqual(result["die_routes"]["stack"]["verified_barrier"], "M8,M6_m")
        self.assertIs(result["routing_policy"]["metal_sharing"], True)
        self.assertEqual(result["planning"]["sharing_nets"], 0)
        self.assertTrue((self.output / "5_route.def").is_file())

    def test_disabled_sharing_in_joint_gr_preserves_stack_barrier(self):
        os.environ["F3DGR_METAL_SHARING"] = "0"
        self.stack_args()
        self.run_pipeline()
        result = json.loads((self.work / "run.json").read_text())
        self.assertIs(result["routing_policy"]["metal_sharing"], False)
        self.assertEqual(result["routing_environment"]["F3DGR_METAL_SHARING"], "0")
        self.assertEqual(result["die_routes"]["stack"]["verified_barrier"], "M8,M6_m")

    def test_joint_rejects_sharing_when_disabled(self):
        os.environ["F3DGR_METAL_SHARING"] = "0"
        self.stack_args()
        self.stack_plan = self.joint_plan(1)
        self.assert_failed_closed("sharing counts")
        self.assertEqual(self.commands, [])

    def test_joint_rejects_stale_policy_before_drt(self):
        self.stack_args()
        self.stack_plan["metal_sharing"] = False
        self.assert_failed_closed("F3DGR_METAL_SHARING")
        self.assertEqual(self.commands, [])

    def test_stack_rejects_stock_binary_before_gr(self):
        self.stack_args()
        self.args.f3dgr_stack_openroad = sys.executable
        with self.assertRaisesRegex(ValueError, "lacks the Pin3D routing barrier"):
            self.run_pipeline()
        self.assertFalse(self.work.exists())

    def test_stack_wrong_active_layers_block_publication(self):
        self.stack_args()
        self.stack_log = "PIN3D_DRT_BARRIER_ACTIVE M10,M6_m\n"
        self.assert_failed_closed("routing barrier")
        self.assertEqual(self.commands, ["route-stack"])

    def test_stack_guides_only_needs_no_drt_binary(self):
        self.stack_args()
        self.args.guides_only = True
        self.args.f3dgr_stack_openroad = None
        self.run_pipeline()
        self.assertEqual(self.commands, [])
        self.assertEqual(list(self.output.iterdir()), [])
        self.assertEqual(json.loads((self.work / "run.json").read_text())["status"], "guides_only")

    def test_joint_repair_defaults_to_full_gr_with_metal_sharing(self):
        args = runner.arguments(["--check-tools", "--platform", "nangate45_3D",
                                 "--f3dgr-mode", "joint",
                                 "--f3dgr-repair", "1", "--flute-dir", str(self.root)])
        self.assertEqual(args.f3dgr_incremental, 0)
        self.assertTrue(runner.metal_sharing_enabled(args.f3dgr_mode))

    def test_joint_repair_reexports_and_routes_repaired_checkpoint(self):
        self.joint_repair_args()
        calls = []
        exports = []
        original_adapter = self.adapter

        def adapter(run, exe, name, **opts):
            if name == "export":
                exports.append(opts["input_def"])
            if name == "assemble":
                for ext in ("v", "sdc"):
                    self.assertEqual(opts[f"input_{ext}"], str(self.work / "repaired" / f"4_cts.{ext}"))
            original_adapter(run, exe, name, **opts)

        def engine(run, exe, flute, threads, source, repair_dir=None):
            calls.append((source, repair_dir))
            run.metadata["planning"] = self.joint_plan(1 if repair_dir else 2)
            if repair_dir:
                shutil.copytree(source, repair_dir)
                (repair_dir / "repair_cells.tsv").touch()
            else:
                folder = run.work / "engine"
                folder.mkdir()
                for name in ("route_plan.json", "routed_design.json"):
                    (folder / name).write_text("{}")

        self.adapter = adapter
        with mock.patch.dict(sys.modules, {"f3dgr_joint": mock.Mock(route_joint=engine),
                                           "repair_contract": mock.Mock(validate_repair=lambda *_: {})}):
            self.run_pipeline()
        repaired = self.work / "repaired"
        self.assertEqual(calls, [(self.source, repaired), (repaired, None)])
        self.assertEqual(exports, [str(d / "4_cts.def") for d in (self.source, repaired)])
        self.assertEqual(self.commands, ["route-bottom", "route-top", "check-assembled"])
        first = json.loads((self.work / "pre-repair/run.json").read_text())
        result = json.loads((self.work / "run.json").read_text())
        self.assertEqual(first["status"], "repaired")
        self.assertIs(first["routing_policy"]["metal_sharing"], True)
        self.assertTrue(result["routing_policy"]["cell_repair"])
        for record in (first, result):
            self.assertIs(record["routing_policy"]["incremental"], False)
            self.assertEqual(record["routing_policy"]["repair_rc"], "placement_changed_nets_per_phase")
            self.assertEqual(record["routing_policy"]["hbt_positions"], "movable_until_drt")
        self.assertEqual(first["planning"], self.joint_plan(1))
        self.assertEqual(result["repair"]["planning"], self.joint_plan(1))
        self.assertEqual(result["planning"], self.joint_plan(2))

    def test_joint_repair_requires_rc_command_before_export_or_tool_check(self):
        self.joint_repair_args()
        binary = Path(self.args.f3dgr_joint_openroad)
        binary.write_bytes(b"::pin3d_joint_route\x00PIN3D_JOINT_RC_REPLAY\x00PIN3D_JOINT_RETAINED_PORTALS")
        for check_tools in (False, True):
            for incremental in (0, 1):
                with self.subTest(check_tools=check_tools, incremental=incremental):
                    self.args.check_tools = check_tools
                    self.args.f3dgr_incremental = incremental
                    with self.assertRaisesRegex(ValueError, "per-phase repair RC support"):
                        self.run_pipeline()
                    self.assertFalse(self.work.exists())
                    self.assertFalse(self.output.exists())
        self.args.f3dgr_incremental = self.args.f3dgr_repair = 0
        self.args.check_tools = True
        self.run_pipeline()
        self.assertFalse(self.work.exists())

    def test_repair_rc_failure_aborts_before_second_gr_and_drt(self):
        self.joint_repair_args()
        engine = mock.Mock(side_effect=ValueError("RC refresh failed"))
        with mock.patch.dict(sys.modules, {"f3dgr_joint": mock.Mock(route_joint=engine)}):
            self.assert_failed_closed("RC refresh failed")
        engine.assert_called_once()
        self.assertEqual(engine.call_args.kwargs["repair_dir"], self.work / "repaired")
        first = json.loads((self.work / "pre-repair/run.json").read_text())
        self.assertEqual(first["status"], "failed")
        self.assertEqual(self.commands, [])

    def test_incremental_rejects_old_binary_before_export(self):
        self.joint_repair_args()
        self.args.f3dgr_incremental = 1
        with self.assertRaisesRegex(ValueError, "F3DGR_JOINT_OPENROAD lacks incremental RC checkpoint support.*"
                                    "Rebuild OpenROAD-Research with src/3dgr"):
            self.run_pipeline()
        self.assertFalse(self.work.exists())

    def test_incremental_uses_last_checkpoint_and_runs_stack_once(self):
        self.stack_args()
        self.args.f3dgr_incremental = self.args.f3dgr_repair = 1
        binary = self.root / "joint_openroad"
        binary.write_text("::pin3d_with_repair_rc PIN3D_JOINT_RC_REPLAY PIN3D_JOINT_RETAINED_PORTALS")
        binary.chmod(0o755)
        self.args.f3dgr_joint_openroad = str(binary)
        calls = []

        def engine(run, exe, flute, threads, source, *, previous, repair_dir, repair_step, **kw):
            self.assertTrue(kw["save_rc"])
            self.assertEqual(previous, calls[-1][0] if calls else None)
            self.assertEqual(source, calls[-1][1] if calls else self.source)
            calls.append((run.work, repair_dir, repair_step))
            run.metadata["planning"] = self.joint_plan(1)
            if repair_dir:
                shutil.copytree(source, repair_dir)
            else:
                self.assertEqual(source, self.work/"repaired")
                (run.work/"engine").mkdir()
                for f in ("route_plan.json", "routed_design.json"):
                    (run.work/"engine"/f).write_text("{}")

        with mock.patch.dict(sys.modules, {"f3dgr_joint": mock.Mock(route_joint=engine),
                                           "repair_contract": mock.Mock(validate_repair=lambda *_: {})}):
            self.run_pipeline()
        self.assertEqual([item[2] for item in calls],
                         ["upper_design","upper_timing","bottom_design","bottom_timing",None])
        self.assertEqual(self.commands, ["route-stack", "check-assembled"])
        result = json.loads((self.work/"run.json").read_text())
        self.assertEqual(len(result["repair"]["stages"]), 4)
        self.assertTrue(result["routing_policy"]["incremental"])

    def test_bad_joint_eco_never_reaches_drt(self):
        self.joint_repair_args()

        def engine(run, exe, flute, threads, source, repair_dir=None):
            run.metadata["planning"] = self.joint_plan(0)
            shutil.copytree(source, repair_dir)

        contract = mock.Mock()
        contract.validate_repair.side_effect = ValueError("bad ECO")
        with mock.patch.dict(sys.modules, {"f3dgr_joint": mock.Mock(route_joint=engine),
                                           "repair_contract": contract}):
            self.assert_failed_closed("bad ECO")
        self.assertEqual(self.commands, [])

    def test_wrong_grt_backend_blocks_publication(self):
        self.wrong_backend = True
        self.assert_failed_closed("requested GRT backend")

    def test_drc_and_incomplete_routing_block_publication(self):
        self.drc = 1
        self.assert_failed_closed("DRCs")
        self.assertEqual(self.commands[-2:], ["route-bottom", "route-top"])
        result = json.loads((self.work / "run.json").read_text())
        self.assertEqual(result["drc_counts"], {"bottom": 1, "top": 1})
        self.assertFalse((self.work / "assembled").exists())

    def test_split_requires_unchanged_geometry_on_each_die(self):
        self.fixed_geometry = False
        self.assert_failed_closed("bottom DRT did not confirm fixed HBT")
        self.assertNotIn("route-top", self.commands)

    def test_missing_route_completion_blocks_publication(self):
        self.routed = False
        self.assert_failed_closed("not completely routed")

    def test_parent_connectivity_change_blocks_publication(self):
        self.checks["connectivity_unchanged"] = False
        self.assert_failed_closed("parent-net connectivity")

    def test_input_change_during_run_blocks_publication(self):
        self.mutate_input = True
        self.assert_failed_closed("changed while F3DGR")

    def test_reused_output_is_not_overwritten(self):
        self.output.mkdir()
        (self.output / "keep").write_text("prior")
        with self.assertRaisesRegex(ValueError, "Output must be empty"):
            self.run_pipeline()
        self.assertEqual((self.output / "keep").read_text(), "prior")
        self.assertFalse(self.work.exists())

    def test_final_stack_check_failure_blocks_publication(self):
        self.fail_step = "check-assembled"
        self.assert_failed_closed("tool failed")

    def test_publish_copy_failure_cleans_temporary_files_for_retry(self):
        self.output.mkdir()
        staged = self.root / "staged"
        staged.mkdir()
        for ext in ("def", "v", "sdc"):
            (staged / f"5_route.{ext}").write_text("data")
        with mock.patch.object(runner.shutil, "copyfileobj", side_effect=OSError("interrupted")):
            with self.assertRaisesRegex(OSError, "interrupted"):
                runner.publish(staged, self.output)
        self.assertEqual(list(self.output.iterdir()), [])
        runner.publish(staged, self.output)
        self.assertEqual(len(list(self.output.iterdir())), 3)

    def test_in_place_publication_removes_stale_native_database(self):
        self.output = self.source
        self.args.output = self.source
        self.args.in_place = True
        (self.source / "5_route.odb").write_bytes(b"old route")
        (self.source / "5_route.incomplete").touch()
        self.run_pipeline()
        self.assertFalse((self.source / "5_route.odb").exists())
        # Make owns the checkpoint marker and clears it only after process exit.
        self.assertTrue((self.source / "5_route.incomplete").exists())


if __name__ == "__main__":
    unittest.main()
