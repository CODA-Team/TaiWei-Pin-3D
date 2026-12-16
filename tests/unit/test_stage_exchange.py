"""End-to-end checks of the portable stage CLI, without EDA dependencies."""

import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

UTIL = Path(__file__).resolve().parents[2] / "util"
FIXTURE = Path(__file__).resolve().parent / "fixtures" / "stage_exchange"
COPIER = [sys.executable, UTIL / "example_design_opt.py", "--input", "{input}", "--output", "{output}"]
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

    def cli(self, action, *args, stage="design-opt", variant="trial", ok=True):
        cmd = [sys.executable, "-B", UTIL / "stage_exchange.py", "--repo-root", self.root,
               action, "--bundle", self.bundle]
        if action in ("export", "run"):
            cmd.extend(["--platform", "nangate45_3D", "--design", "tiny", "--source", "base",
                        "--stage", stage])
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

    def test_export_all_stage_boundaries(self):
        for stage, src, dst, resume in [
            ("io-place", "2_3_floorplan_3d", "2_4_floorplan_io", "ord-place-macro-upper"),
            ("macro-upper", "2_4_floorplan_io", "2_5_place_macro_upper", "ord-place-macro-bottom"),
            ("macro-bottom", "2_5_place_macro_upper", "2_5_place_macro_bottom", "ord-3d-pdn-only"),
            ("macro-place", "2_4_floorplan_io", "2_5_place_macro_bottom", "ord-3d-pdn-only"),
            ("pdn", "2_5_place_macro_bottom", "2_floorplan", "ord-global-place"),
            ("global-place", "2_floorplan", "3_global_place", "ord-legalize"),
            ("legalize", "3_global_place", "3_legalize", "ord-design-opt"),
            ("placement", "2_floorplan", "3_legalize", "ord-design-opt"),
            ("design-opt", "3_legalize", "3_place", "ord-cts"),
            ("cts-owner", "3_place", "4_0_cts", "ord-cts-post"),
            ("cts-post", "4_0_cts", "4_cts", "ord-route-global"),
            ("cts", "3_place", "4_cts", "ord-route-global"),
            ("route", "4_cts", "5_route", "ord-final"),
        ]:
            with self.subTest(stage=stage):
                self.bundle = self.root / stage
                for ext in EXTS:
                    shutil.copyfile(FIXTURE / f"3_legalize.{ext}", self.base / f"{src}.{ext}")
                self.cli("export", stage=stage)
                manifest = json.loads((self.bundle / "manifest.json").read_text())
                self.assertEqual((manifest["input_stem"], manifest["output_stem"], manifest["resume"]),
                                 (src, dst, resume))
                self.assertEqual({p.name for p in (self.bundle / "input").iterdir()},
                                 {f"{src}.{ext}" for ext in EXTS})
                self.assertEqual(list((self.bundle / "output").iterdir()), [])

    def test_run_noop_preserves_source_and_publishes_only_triple(self):
        result = self.cli("run", "--", *COPIER)
        self.assertIn("matching TaiWei checkout", result.stdout)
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
        self.assertTrue((self.bundle / "tool.log").is_file())
        self.cli("import", ok=False)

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
        sdc.unlink()
        self.cli("import", ok=False)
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
src = pathlib.Path(os.environ['TAIWEI_INPUT_DIR'])
dst = pathlib.Path(os.environ['TAIWEI_OUTPUT_DIR'])
for path in src.iterdir():
    shutil.copyfile(path, dst / (os.environ['TAIWEI_OUTPUT_STEM'] + path.suffix))
sys.exit(17)
"""
        result = self.cli("run", "--", sys.executable, "-c", command, ok=False)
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
