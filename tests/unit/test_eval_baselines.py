"""Exercise the public comparison and release CLIs with isolated fixtures."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from util.compare_eval_baselines import INNOVUS_KEYS, LEGACY_GCD_KEYS
from util.extract_eval_metrics import (
    COMPARE_BY_METRIC, COVERAGE_OPENROAD_METRICS, HOLD_OPENROAD_METRICS,
    REQUIRED_OPENROAD_METRICS, metric_unit,
)

COMPARE = "compare_eval_baselines.py"
CI = "run_internal_ci.py"
SNAPSHOT = "baseline_snapshot.py"
HOLD = "finish__timing__hold__violations"


def native(time_unit="ns", legacy=False):
    keys = REQUIRED_OPENROAD_METRICS + (() if legacy else HOLD_OPENROAD_METRICS + COVERAGE_OPENROAD_METRICS)
    report = {key: {"value": 0, "compare": COMPARE_BY_METRIC[key]} for key in keys}
    report["_meta"] = {
        "tool": "OpenROAD", "report_dir": "/tmp/build",
        "time_unit_source": "--openroad-time-unit" if legacy else "6_finish.rpt",
        "units": {key: metric_unit(key, time_unit, "W") for key in keys},
    }
    return report


class Fixture(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.temp = Path(temp.name)
        self.repo = self.temp / "repo"
        self.repo.mkdir()
        self.env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")

    def write(self, name, contents):
        path = self.repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents if isinstance(contents, str) else json.dumps(contents))
        return path

    def cli(self, script, *args, code=0):
        proc = subprocess.run(
            [sys.executable, ROOT / "util" / script, *args, "--repo-root", self.repo],
            cwd=self.repo, env=self.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        )
        self.assertEqual(proc.returncode, code, proc.stdout)
        return proc.stdout


class ComparisonTests(Fixture):
    def setUp(self):
        super().setUp()
        self.write("test/T/gcd/ord/run.sh", "")
        self.current = self.write("reports/T/gcd/ORD_CI__ord/openroad_eval.json", native())
        self.baseline = self.repo / "designs/T/gcd/ci/ord/openroad_eval.json"
        self.reference = "reports/T/gcd/control/openroad_eval.json"

    def test_missing_is_read_only_and_promotion_is_explicit(self):
        for option in ([], ["--no-sync-missing"]):
            self.assertIn("missing baseline", self.cli(COMPARE, "--openroad-only", *option, code=1))
            self.assertFalse(self.baseline.exists())
        self.cli(COMPARE, "--openroad-only", "--seed-missing")
        initial = self.baseline.read_text()
        self.assertNotIn("report_dir", initial)
        self.assertIn("units", initial)
        self.cli(CI, "--openroad-only", "--compare-only")
        payload = native()
        payload[HOLD]["value"] = 1
        self.write(self.current, payload)
        self.assertIn(HOLD, self.cli(COMPARE, "--openroad-only", "--seed-missing", code=1))
        self.assertEqual(initial, self.baseline.read_text())

    def test_previous_report_blocked_after_interrupted_retry(self):
        self.write(self.reference, native())
        for variant in ("control", "ORD_CI__ord"):
            for stem in ("5_route", "6_final"):
                marker = self.write(f"results/T/gcd/{variant}/{stem}.incomplete", "")
                self.assertIn("incomplete checkpoint", self.cli(
                    COMPARE, "--reference-variant", "control", code=1))
                marker.unlink()
        self.cli(COMPARE, "--reference-variant", "control")

    def test_incomplete_batch_does_not_seed(self):
        self.write("test/T/second/ord/run.sh", "")
        second = "reports/T/second/ORD_CI__ord/openroad_eval.json"
        bad = native()
        del bad[HOLD]
        for report in ({}, bad, native(legacy=True), native("unknown"), {"k": {"value": float("nan")}}):
            self.write(second, report)
            self.cli(COMPARE, "full", "--openroad-only", "--seed-missing", code=1)
            self.assertFalse(self.baseline.exists())
        self.cli(COMPARE, "full", "--openroad-only", "--num-shards", "2", "--seed-missing")
        self.assertTrue(self.baseline.is_file())

    def test_reference_variant_requires_independent_matching_reports(self):
        flags = ("--reference-variant", "control")
        self.cli(COMPARE, *flags, code=1)
        self.cli(COMPARE, *flags, "--seed-missing", code=2)
        self.cli(COMPARE, *flags, "--ord-flow-variant", "control", code=2)
        ref = self.write(self.reference, native("ps"))
        self.assertIn("unit mismatch", self.cli(COMPARE, *flags, code=1))
        self.write(ref, native())
        self.cli(COMPARE, *flags)
        self.write(self.current, native(legacy=True))
        self.assertIn("missing in current JSON", self.cli(COMPARE, *flags, code=1))
        ref.unlink()
        os.link(self.current, ref)
        self.assertIn("same file", self.cli(COMPARE, *flags, code=1))
        self.assertIn("same file", self.cli(CI, *flags, code=1))
        self.assertFalse(self.baseline.exists())

    def test_timing_coverage_is_enforced_for_modern_reports(self):
        self.write(self.reference, native())
        payload = native()
        payload[COVERAGE_OPENROAD_METRICS[0]]["value"] = 1
        self.write(self.current, payload)
        result = self.cli(COMPARE, "--reference-variant", "control", code=1)
        self.assertIn(COVERAGE_OPENROAD_METRICS[0], result)
        for key in COVERAGE_OPENROAD_METRICS:
            del payload[key]
        payload["_meta"]["time_unit_source"] = "--openroad-time-unit"
        self.write(self.current, payload)
        self.assertIn("check_setup", self.cli(COMPARE, "--openroad-only", "--seed-missing", code=1))
        self.assertFalse(self.baseline.exists())

    def test_archives_and_gcd_limits_have_reduced_coverage(self):
        self.write(self.reference, native(legacy=True))
        flags = ("--reference-variant", "control")
        self.assertIn("reduced coverage", self.cli(COMPARE, *flags))
        legacy = {k: native()[k] for k in LEGACY_GCD_KEYS}
        self.write(self.baseline, legacy)
        self.assertIn("legacy GCD", self.cli(COMPARE, "--openroad-only"))
        payload = native()
        payload[HOLD]["value"] = 1
        self.write(self.current, payload)
        self.assertIn("zero hold", self.cli(COMPARE, "--openroad-only", code=1))
        self.assertIn("zero hold", self.cli(COMPARE, *flags, code=1))
        self.write(self.baseline, {})
        self.assertIn("empty evaluation", self.cli(COMPARE, "--openroad-only", code=1))

    def test_supported_contract_still_requires_innovus(self):
        self.cli(COMPARE, "--flow", "ord", "--seed-missing", code=1)
        self.assertFalse(self.baseline.exists())
        report = {k: {"value": 0, "compare": COMPARE_BY_METRIC[k]} for k in INNOVUS_KEYS}
        report["_meta"] = {"tool": "Innovus", "units": {
            k: metric_unit(k, "ns", "mW") for k in INNOVUS_KEYS}}
        path = self.write(self.current.with_name("innovus_eval.json"), report)
        self.cli(COMPARE, "--flow", "ord", "--seed-missing")
        self.cli(COMPARE, "--flow", "ord")
        report["_meta"]["units"]["finish__power__total"] = "unknown"
        self.write(path, report)
        self.cli(COMPARE, "--flow", "ord", code=1)

    def test_native_ci_forwards_run_only_and_rejects_cached_status(self):
        self.assertIn("missing baseline", self.cli(CI, "--openroad-only", code=1))
        self.write(self.baseline, native())
        self.write("run_logs/status/ord__T__gcd.json", {"status": "ok"})
        stub = """import os, sys
from pathlib import Path
assert '--run-only' in sys.argv
assert os.environ['FLOW_VARIANT'] == 'ORD_CI__ord'
"""
        self.write("run_experiments.py", stub)
        self.assertIn("stale report", self.cli(CI, "--openroad-only", code=1))
        self.write("run_experiments.py", stub + "Path('reports/T/gcd/ORD_CI__ord/openroad_eval.json').touch()")
        self.cli(CI, "--openroad-only")


class SnapshotTests(Fixture):
    def setUp(self):
        super().setUp()
        self.write("test/common/run_stage.sh", """set -eu
[[ "$5" == ord-show-config ]]
echo "$PWD $* ${PAR_SEED:-1}"
""")
        self.write("designs/T/gcd/config2d.mk", "2D")
        self.write("designs/T/gcd/config.mk", "3D")
        tool = self.write("../tool", '#!/bin/sh\necho "test version $1"\n')
        tool.chmod(0o755)
        self.env.update(OPENROAD_EXE=str(tool), YOSYS_EXE=str(tool), ORFS_DIR=str(self.temp / "orfs"))
        for args in (["init", "-q"], ["add", "."], ["-c", "user.name=fixture", "-c",
                      "user.email=fixture@example.org", "commit", "-qm", "fixture"]):
            subprocess.run(["git", *args], cwd=self.repo, check=True)
        self.path = self.temp / "frozen.json"
        self.create = ("create", self.path, "--tech", "T", "--case", "gcd", "--variant", "base")

    def test_verify_inputs_and_detect_changed_configuration_and_manifest(self):
        receipt = self.write("../receipt", "source")
        self.cli(SNAPSHOT, *self.create, "--input", receipt)
        self.cli(SNAPSHOT, *self.create, code=1)
        self.cli(SNAPSHOT, "verify", self.path)
        self.assertNotIn(str(self.repo), self.path.read_text())
        receipt.write_text("changed")
        self.assertIn("files_sha256", self.cli(SNAPSHOT, "verify", self.path, code=1))
        receipt.write_text("source")
        self.env["PAR_SEED"] = "424242"
        self.assertIn("config", self.cli(SNAPSHOT, "verify", self.path, code=1))
        document = json.loads(self.path.read_text())
        document["data"]["config"] = []
        self.write(self.path, document)
        self.assertIn("SHA-256 mismatch", self.cli(SNAPSHOT, "verify", self.path, code=1))

    def test_dirty_requires_opt_in_and_tracks_new_scripts(self):
        script = self.write("util/new.py", "a")
        self.write("designs/T/gcd/config.mk", "changed")
        self.cli(SNAPSHOT, *self.create, code=1)
        self.assertFalse(self.path.exists())
        self.cli(SNAPSHOT, *self.create, "--allow-dirty")
        self.cli(SNAPSHOT, "verify", self.path)
        changes = json.loads(self.path.read_text())["data"]["sources"]["flow"]["changes"]
        self.assertIn("sha256", changes["util/new.py"])
        self.assertIn("designs/T/gcd/config.mk", changes)
        script.write_text("b")
        self.assertIn("sources", self.cli(SNAPSHOT, "verify", self.path, code=1))


if __name__ == "__main__":
    unittest.main()
