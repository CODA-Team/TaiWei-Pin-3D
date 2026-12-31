"""End-to-end checks of the portable stage CLI, without EDA dependencies."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from util.handoff_stages import INSERTABLE, STAGES, after_stage

UTIL = ROOT / "util"
FIXTURE = Path(__file__).resolve().parent / "fixtures" / "stage_exchange"
COPIER = [sys.executable, UTIL / "example_design_opt.py"]
EXTS = ("def", "v", "sdc")


class StageExchangeTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="test exchange ")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.case = Path("nangate45_3D/tiny")
        self.base = self.root / "results" / self.case / "base"
        self.trial = self.base.with_name("trial")
        self.bundle = self.root / "my experiment"
        self.output = self.bundle / "output"
        shutil.copytree(FIXTURE, self.base)
        for ext in ("odb", "enc"):
            (self.base / f"3_legalize.{ext}").write_bytes(b"unrelated native state")

    def cli(self, action, *args, stage="design-opt", after=None, variant="trial", source="base", ok=True):
        cmd = [sys.executable, "-B", UTIL / "stage_exchange.py", "--repo-root", self.root,
               action, "--bundle", self.bundle]
        if action in ("export", "run"):
            cmd.extend(["--platform", "nangate45_3D", "--design", "tiny", "--source", source,
                        "--after" if after else "--stage", after or stage])
        if action in ("import", "run"):
            cmd.extend(["--variant", variant])
        result = subprocess.run([*cmd, *args], text=True, capture_output=True)
        self.assertEqual(result.returncode == 0, ok, result.stdout + result.stderr)
        if not ok:
            self.assertNotIn("Traceback", result.stderr)
        return result

    def prepare(self):
        self.cli("export")
        for ext in EXTS:
            shutil.copyfile(self.bundle / "input" / f"3_legalize.{ext}", self.output / f"3_place.{ext}")

    def seed_stage(self, stem):
        for ext in EXTS:
            shutil.copyfile(FIXTURE / f"3_legalize.{ext}", self.base / f"{stem}.{ext}")

    def test_resume_targets_match_native_stage_order(self):
        # Make tracks checkpoint order. The launcher runs the corresponding targets.
        makefile = (ROOT / "Makefile").read_text().replace("\\\n", " ")
        checkpoints = makefile.split("ord_checkpoints :=", 1)[1].splitlines()[0].split()
        launcher = (ROOT / "test/openroad/ORD_3D_NEW_FLOW.sh").read_text()
        backend = launcher.split("backend=(", 1)[1].split("\n)", 1)[0]
        native = launcher.split("native) route_stages=(", 1)[1].split(")", 1)[0]
        backend = backend.replace('"${route_stages[@]}"', "\n".join(native.split()))
        targets = [s.strip() for s in backend.splitlines() if s.strip().startswith("ord-")]
        self.assertEqual(len(checkpoints), len(targets))
        for name, stage in STAGES.items():
            with self.subTest(stage=name):
                index = checkpoints.index(stage.output_stem)
                # Combined stages cross two native checkpoints.
                span = 2 if name in {"macro-place", "placement", "cts", "route"} else 1
                self.assertEqual(stage.input_stem, checkpoints[index - span])
                self.assertEqual(stage.resume, targets[index + 1])

    def test_insertions_keep_the_checkpoint_and_resume_after_it(self):
        self.assertEqual(set(INSERTABLE), {"global-place", "legalize", "design-opt", "cts-owner", "cts"})
        for name in INSERTABLE:
            with self.subTest(after=name):
                self.bundle = self.root / name
                stage = after_stage(name)
                self.assertEqual(stage.input_stem, STAGES[name].output_stem)
                self.assertEqual(stage.output_stem, stage.input_stem)
                self.seed_stage(stage.input_stem)
                result = self.cli("run", "--", *COPIER, after=name, variant=name)
                self.assertIn("START_FROM=" + STAGES[name].resume, result.stdout)
                receipt = json.loads((self.bundle / f"{name}.receipt.json").read_text())
                self.assertEqual(receipt["schema"], 2)
                self.assertEqual(receipt["edit_mode"], "geometry")
                self.assertEqual(receipt["input_sha256"], receipt["output_sha256"])
                self.assertEqual(set(receipt["output_sha256"]), {f"{stage.input_stem}.{ext}" for ext in EXTS})

    def test_chain_after_cts_never_carries_an_odb_or_prior_timing(self):
        self.seed_stage("4_cts")
        self.cli("run", "--", *COPIER, after="cts")
        self.bundle = self.root / "second"
        script = """import os, json, shutil
from pathlib import Path
info = json.loads(Path(os.environ['TAIWEI_CHECKPOINT_MANIFEST']).read_text())
assert info['identity']['variant'] == 'trial' and info['producer'] == 'external-after'
assert set(info['artifacts']) == {'def', 'v', 'sdc'} and 'timing' not in info
assert os.environ['TAIWEI_AFTER'] == 'cts' and os.environ['TAIWEI_EDIT_MODE'] == 'geometry'
shutil.copyfile(os.environ['DEF_IN'], os.environ['DEF_OUT'])
"""
        self.cli("run", "--", sys.executable, "-c", script, after="cts", source="trial", variant="second")
        doc = json.loads((self.base.parent / "second/4_cts.manifest.json").read_text())
        self.assertEqual(doc["provenance"]["source_variant"], "trial")
        self.assertEqual(doc["identity"]["variant"], "second")

    def test_insertion_modes_and_offline_round_trip(self):
        self.seed_stage("4_cts")
        self.cli("export", after="cts")
        for ext in ("def", "v"):
            src = self.base / f"4_cts.{ext}"
            (self.output / src.name).write_text(src.read_text().replace("BUF_X1", "BUF_X2"))
        self.assertIn("Placement masters", self.cli("import", ok=False).stderr)
        self.assertFalse(self.trial.exists())
        self.bundle = self.root / "netlist"
        self.cli("export", "--edit-mode", "netlist", after="cts")
        target = self.bundle / "output"
        shutil.copyfile(self.output / "4_cts.def", target / "4_cts.def")
        self.cli("validate", ok=False)  # netlist mode always requires both views
        shutil.copyfile(self.output / "4_cts.v", target / "4_cts.v")
        self.cli("validate")
        self.cli("import")
        self.assertIn("BUF_X2", (self.trial / "4_cts.v").read_text())
        self.assertIn("BUF_X1", (self.base / "4_cts.v").read_text())
        self.assertEqual((self.trial / "4_cts.sdc").read_bytes(), (self.base / "4_cts.sdc").read_bytes())

    def test_insertion_fails_before_tool_and_rejects_wrong_boundaries(self):
        self.cli("export", after="route", ok=False)
        self.cli("export", "--stage", "cts", after="cts", ok=False)
        self.cli("export", "--edit-mode", "netlist", ok=False)
        self.cli("export", "--edit-mode", "anything", after="cts", ok=False)
        self.cli("run", "--", *COPIER, after="legalize", variant="base", ok=False)
        self.assertFalse(self.bundle.exists())
        self.cli("export", after="legalize")
        path = self.bundle / "manifest.json"
        meta = json.loads(path.read_text())
        meta["resume"] = "ord-final"
        path.write_text(json.dumps(meta))
        self.assertIn("disagree", self.cli("import", ok=False).stderr)

    def test_manifest_snapshot_separate_from_checked_files(self):
        files = {f"3_legalize.{ext}": hashlib.sha256((self.base / f"3_legalize.{ext}").read_bytes()).hexdigest()
                 for ext in EXTS}
        identity = dict(platform="nangate45_3D", design="tiny", variant="base", stage="3_legalize")
        sidecar = self.base / "3_legalize.manifest.json"
        sidecar.write_text(json.dumps(dict(schema_version=1, identity=identity, sha256=files)))
        self.cli("export", after="legalize")
        self.assertEqual(len(list((self.bundle / "input").iterdir())), 3)
        self.assertEqual(sidecar.read_bytes(), (self.bundle / "source.manifest.json").read_bytes())
        shutil.copyfile(self.base / "3_legalize.def", self.output / "3_legalize.def")
        self.cli("validate")
        (self.bundle / "source.manifest.json").write_text("{}")
        self.assertIn("manifest changed", self.cli("import", ok=False).stderr)
        self.bundle = self.root / "other"
        with (self.base / "3_legalize.sdc").open("a") as out:
            out.write("# changed after capture\n")
        self.assertIn("does not match", self.cli("export", after="legalize", ok=False).stderr)

    def test_export_all_stage_boundaries(self):
        for name, (src, dst, resume) in STAGES.items():
            with self.subTest(stage=name):
                self.bundle = self.root / name
                self.seed_stage(src)
                self.cli("export", stage=name)
                manifest = json.loads((self.bundle / "manifest.json").read_text())
                self.assertEqual((manifest["input_stem"], manifest["output_stem"], manifest["resume"]),
                                 (src, dst, resume))
                self.assertEqual({p.name for p in (self.bundle / "input").iterdir()},
                                 {f"{src}.{ext}" for ext in EXTS})
                self.assertEqual(list((self.bundle / "output").iterdir()), [])

    def test_run_noop_preserves_source_and_publishes_only_triple(self):
        result = self.cli("run", "--", *COPIER)
        self.assertIn("matching TaiWei checkout", result.stdout)
        self.assertIn("physical not_run, equivalence not_run", result.stdout)
        self.assertIn("START_FROM=ord-cts", result.stdout)
        self.assertIn("nangate45_3D trial openroad tiny", result.stdout)
        self.assertEqual({p.name for p in self.trial.iterdir()}, {f"3_place.{ext}" for ext in EXTS})
        receipt = json.loads((self.bundle / "trial.receipt.json").read_text())
        for ext in EXTS:
            original = (FIXTURE / f"3_legalize.{ext}").read_bytes()
            self.assertEqual((self.base / f"3_legalize.{ext}").read_bytes(), original)
            self.assertEqual((self.trial / f"3_place.{ext}").read_bytes(), original)
            self.assertEqual(receipt["output_sha256"][f"3_place.{ext}"], hashlib.sha256(original).hexdigest())
        self.assertEqual(receipt["checks"]["equivalence"]["status"], "not_run")
        self.assertEqual(receipt["checks"]["inherited_files"], ["3_place.sdc"])
        self.assertFalse((self.output / "3_place.sdc").exists())
        self.assertTrue((self.bundle / "tool.log").is_file())
        self.cli("import", ok=False)

    def test_def_only_placement_uses_verified_inputs_without_editing_output(self):
        self.seed_stage("2_floorplan")
        self.cli("export", stage="placement")
        placed = self.output / "3_legalize.def"
        original = (self.base / "2_floorplan.def").read_text()
        placed.write_text(original.replace("BUF_X1_bottom", "BUF_X2_bottom"))
        self.cli("import", ok=False)
        placed.write_text(original.replace("2280 2800", "2660 2800"))
        verilog = self.output / "3_legalize.v"
        verilog.symlink_to(self.root / "absent")
        self.cli("validate", ok=False)
        verilog.unlink()
        checks = json.loads(self.cli("validate").stdout)
        self.assertEqual(checks["inherited_files"], ["3_legalize.v", "3_legalize.sdc"])
        self.assertFalse(self.trial.exists())
        self.cli("import")
        self.assertEqual(list(self.output.iterdir()), [placed])
        self.assertEqual((self.trial / placed.name).read_bytes(), placed.read_bytes())
        for ext in ("v", "sdc"):
            self.assertEqual((self.trial / f"3_legalize.{ext}").read_bytes(),
                             (self.base / f"2_floorplan.{ext}").read_bytes())

    def test_design_opt_and_cts_require_explicit_verilog(self):
        for name in ("design-opt", "cts-owner", "cts-post", "cts"):
            with self.subTest(stage=name):
                stage = STAGES[name]
                self.seed_stage(stage.input_stem)
                self.bundle = self.root / name
                self.cli("export", stage=name)
                shutil.copyfile(self.base / f"{stage.input_stem}.def",
                                self.bundle / "output" / f"{stage.output_stem}.def")
                error = self.cli("import", ok=False)
                self.assertIn(f"{stage.output_stem}.v", error.stderr)
                self.assertFalse(self.trial.exists())

    def test_router_must_supply_verilog_for_changed_def_netlist(self):
        self.seed_stage("4_cts")
        self.cli("export", stage="route")
        routed = (self.base / "4_cts.def").read_text().replace(
            " + USE SIGNAL ;", " + ROUTED M5 ( 1 2 ) ( 3 2 ) + USE SIGNAL ;")
        out = self.output / "5_route.def"
        out.write_text(routed)
        self.cli("validate")
        out.write_text(routed.replace("BUF_X1_bottom", "BUF_X2_bottom"))
        self.cli("import", ok=False)
        netlist = (self.base / "4_cts.v").read_text()
        (self.output / "5_route.v").write_text(netlist.replace("BUF_X1_bottom", "BUF_X2_bottom"))
        self.cli("import")
        self.assertTrue((self.trial / "5_route.sdc").is_file())

    def test_make_passes_resolved_paths_to_a_def_only_tool(self):
        # Use the real Make target and a stand-in for the native checker.
        # Make's library rules need a space-free work root. The tool path can contain spaces.
        tool = self.root / "my placement tool"
        tool.write_text("""#!/bin/bash
set -eu
test -s "$V_IN"
test -s "$SDC_IN"
test "$USE_FLOW" = openroad
test -n "$TECH_LEF"
test -n "$LEF_FILES"
test -n "$LIB_FILES"
test "$TAIWEI_LEC_LIBS" = "$LIB_FILES"
sed 's/2280 2800/2660 2800/' "$DEF_IN" > "$DEF_OUT"
""")
        tool.chmod(0o700)
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            results = work / "results/nangate45_3D/gcd"
            base = results / "base"
            base.mkdir(parents=True)
            for ext in EXTS:
                shutil.copyfile(FIXTURE / f"3_legalize.{ext}", base / f"2_floorplan.{ext}")
            checker = work / "openroad"
            checker.write_text("""#!/bin/bash
set -eu
test "$HANDOFF_STAGE" = placement
test -s "$SDC_IN"
test "$SDC_IN" = "$EXPECTED_INPUT/2_floorplan.sdc"
grep -q '2660 2800' "$DEF_IN"
echo HANDOFF_CHECK_COMPLETE
""")
            checker.chmod(0o700)
            cmd = ["make", "-s", "external-placement", "DESIGN_CONFIG=designs/nangate45_3D/gcd/config.mk",
                   f"WORK_HOME={work}", f"OPENROAD_EXE={checker}", f"EXTERNAL_TOOL={tool}",
                   f"EXPECTED_INPUT={work}/objects/nangate45_3D/gcd/.exchange/trial/input",
                   f"PYTHON_EXE={sys.executable}", "SOURCE_VARIANT=base", "FLOW_VARIANT=trial"]
            env = os.environ.copy()
            env.pop("TAIWEI_LEC_LIBS", None)
            env.pop("EQUIVALENCE_SCRIPT", None)
            result = subprocess.run(cmd, cwd=ROOT, env=env, text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("START_FROM=ord-design-opt", result.stdout)
            self.assertIn("2660 2800", (results / "trial/3_legalize.def").read_text())
            self.assertEqual((base / "2_floorplan.v").read_bytes(), (results / "trial/3_legalize.v").read_bytes())

    def test_resume_uses_the_selected_checkout(self):
        launcher = self.root / "test/openroad/ORD_3D_NEW_FLOW.sh"
        launcher.parent.mkdir(parents=True)
        launcher.write_text('printf "%s %s\\n" "$START_FROM" "$*"\n')
        config = self.root / "designs" / self.case / "config.mk"
        config.parent.mkdir(parents=True)
        config.touch()
        self.prepare()
        command = self.cli("import").stdout.splitlines()[-1]
        result = subprocess.run(["bash", "-c", command], cwd=self.root.parent, text=True,
                                capture_output=True, check=True)
        self.assertEqual(result.stdout.strip(), "ord-cts nangate45_3D trial openroad tiny")

    def test_validate_offline_and_recheck_original_on_import(self):
        self.prepare()
        (self.base / "3_legalize.sdc").write_bytes(b"current_design newer\n")
        self.cli("validate")
        result = self.cli("validate", "--physical", ok=False)
        self.assertIn("Source variant changed", result.stderr)
        self.cli("import", ok=False)
        self.assertFalse(self.trial.exists())
        shutil.copyfile(FIXTURE / "3_legalize.sdc", self.base / "3_legalize.sdc")
        self.cli("import")
        self.assertTrue(self.trial.exists())

    def test_reject_incomplete_source_and_reused_or_nested_bundle(self):
        marker = self.base / "3_legalize.incomplete"
        marker.touch()
        self.cli("export", ok=False)
        marker.unlink()
        self.cli("export")
        self.cli("export", ok=False)
        self.bundle = self.base / "bundle"
        self.cli("export", ok=False)
        self.assertFalse(self.bundle.exists())

    def test_fail_closed_on_unusable_tool_output(self):
        self.prepare()
        for name in ("3_place.odb", "3_place.enc", "3_place.incomplete", "tool.log"):
            extra = self.output / name
            extra.touch()
            self.cli("import", ok=False)
            extra.unlink()
        sdc = self.output / "3_place.sdc"
        sdc.write_bytes(b"")
        self.cli("import", ok=False)
        sdc.unlink()
        sdc.symlink_to(self.base / "3_legalize.sdc")
        self.cli("import", ok=False)
        sdc.unlink()
        sdc.write_bytes((FIXTURE / "3_legalize.sdc").read_bytes() + b"\n")
        self.cli("import", ok=False)
        shutil.copyfile(FIXTURE / "3_legalize.sdc", sdc)
        (self.output / "3_place.v").write_text("module wrong(A,Z); endmodule\n")
        self.cli("import", ok=False)
        self.assertFalse(self.trial.exists())
        self.assertFalse((self.bundle / "trial.receipt.json").exists())

    def test_tampering_and_reuse_are_rejected(self):
        self.prepare()
        for name in ("results", "objects", "reports", "logs"):
            used = self.root / name / self.case / "trial"
            used.mkdir(parents=True)
            self.cli("import", ok=False)
            used.rmdir()
        self.cli("import", variant="../other", ok=False)
        self.cli("import", variant="base", ok=False)
        with (self.bundle / "input/3_legalize.v").open("a") as stream:
            stream.write("// changed after export\n")
        self.cli("validate", ok=False)
        self.cli("import", ok=False)
        self.assertFalse(self.trial.exists())

    def test_failed_tool_cannot_publish_even_complete_outputs(self):
        command = """import os, pathlib, shutil, sys
src, dst = map(pathlib.Path, sys.argv[1:])
for path in src.iterdir():
    shutil.copyfile(path, dst / (os.environ['TAIWEI_OUTPUT_STEM'] + path.suffix))
sys.exit(17)
"""
        result = self.cli("run", "--", sys.executable, "-c", command, "{input}", "{output}", ok=False)
        self.assertIn("exited with 17", result.stderr)
        self.assertTrue((self.bundle / "run.incomplete").exists())
        self.assertEqual(len(list(self.output.iterdir())), 3)
        self.cli("import", ok=False)
        self.assertFalse(self.trial.exists())

    def test_equivalence_hook_must_pass_and_leave_triples_unchanged(self):
        self.prepare()
        hook = self.root / "check design"
        hook.write_text("#!/bin/sh\nexit 9\n")
        hook.chmod(0o700)
        self.cli("validate", "--equivalence-script", hook, ok=False)
        self.cli("import", "--equivalence-script", hook, ok=False)
        hook.write_text('#!/bin/sh\necho changed >> "$3/$4.v"\n')
        self.cli("import", "--equivalence-script", hook, ok=False)
        self.assertFalse(self.trial.exists())
        hook.write_text('#!/bin/sh\ncmp "$1/$2.v" "$3/$4.v"\n')
        self.cli("import", "--equivalence-script", hook)
        receipt = json.loads((self.bundle / "trial.receipt.json").read_text())
        result = receipt["checks"]["equivalence"]
        self.assertEqual(result["status"], "passed")
        self.assertEqual(result["sha256"], hashlib.sha256(hook.read_bytes()).hexdigest())


if __name__ == "__main__":
    unittest.main()
