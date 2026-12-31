"""Stage sidecars without EDA dependencies, including the real Make completion barrier."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from util.checkpoint_manifest import artifacts, publish, read_sample
from util.stage_metrics import build_metrics


ROOT = Path(__file__).resolve().parents[2]


class StageRecordTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.results, self.reports, self.objects = [self.root / name for name in ("results", "reports", "objects")]
        for path in (self.results, self.reports, self.objects):
            path.mkdir()
        self.env = dict(RESULTS_DIR=str(self.results), REPORTS_DIR=str(self.reports), OBJECTS_DIR=str(self.objects),
                        FLOW_HOME=str(self.root), WORK_PLATFORM="asap7_3D", DESIGN_NICKNAME="gcd", FLOW_VARIANT="test",
                        PIN3D_RECORD_TARGET="ord-cts-post", PIN3D_DESIGN_CONFIG="/gcd/config.mk",
                        WRITE_CHECKPOINT_MANIFEST="1", WRITE_STAGE_METRICS="1", SKIP_REPORT_METRICS="0")
        self.marker = self.results / "4_cts.incomplete"
        self.marker.touch()
        self.record = self.objects / ".4_cts.record"
        self.manifest = self.results / "4_cts.manifest.json"
        self.metrics = self.reports / "4_cts.metrics.json"
        for name in artifacts("4_cts", "placement_estimate").values():
            (self.results / name).write_text(name)
        self.fields = dict(stage="4_cts", target="ord-cts-post", time_unit="1ps", openroad="abc123",
                           executable="/bin/openroad", input="4_0_cts.def", input_sdc="4_0_cts.sdc",
                           clock="clk", period="560", rc="placement_estimate", elapsed_ms="1520",
                           setup_ws="2.816691", setup_tns="0", setup_count="0", hold_ws="-0.0142",
                           hold_tns="-0.0198", hold_count="2", max_cap="1", max_slew="2", max_fanout="0",
                           power_w="0.02")

    def capture(self, *extra):
        values = [value for pair in self.fields.items() for value in pair]
        self.record.write_bytes("\0".join([*values, *extra]).encode())

    def test_manifest_order_identity_corner_files_and_hash(self):
        self.capture("LEF_FILES", "/test/a b.lef", "LEF_FILES", "/c.lef", "corner", "ss", "corner", "ff",
                     "lib:ss", "b.lib", "lib:ss", "u.lib", "lib:ff", "ff.lib")
        with patch.dict(os.environ, self.env, TEST_SECRET="do-not-export"):
            publish("4_cts")
        doc = json.loads(self.manifest.read_text())
        self.assertNotIn("do-not-export", self.manifest.read_text())
        self.assertEqual(doc["identity"]["variant"], "test")
        config = doc["configuration"]
        self.assertEqual(config["lef_files"], ["/test/a b.lef", "/c.lef"])
        self.assertEqual(config["corner_lib_files"], {"ss": ["b.lib", "u.lib"], "ff": ["ff.lib"]})
        self.assertEqual(config["clocks"], [{"name": "clk", "period": 560}])
        self.assertEqual(doc["sha256"]["4_cts.def"], hashlib.sha256(b"4_cts.def").hexdigest())
        self.assertNotIn("4_cts.odb", doc["sha256"])
        self.assertTrue(self.marker.exists())  # Make alone clears the marker.
        self.assertFalse(self.record.exists())
        metrics = json.loads(self.metrics.read_text())
        self.assertEqual(metrics["identity"], doc["identity"])
        self.assertEqual(metrics["elapsed_s"], 1.52)
        self.assertEqual(metrics["timing"]["time_unit"], "ps")
        self.assertEqual(metrics["timing"]["setup"]["worst_slack"], 2.816691)
        self.assertEqual(metrics["timing"]["setup"]["wns"], 0)
        self.assertEqual(metrics["timing"]["hold"]["wns"], -0.0142)
        self.assertEqual(metrics["timing"]["hold"]["violating_endpoints"], 2)
        self.assertEqual(metrics["erc"]["max_cap"], 1)
        self.assertNotIn("drc_errors", metrics)

    def test_actual_rc_source_and_missing_slack(self):
        self.fields.update(stage="6_final", time_unit="1ns", rc="global_route_estimate", setup_ws="Inf",
                           hold_ws="1e35", power_w="NaN")
        self.capture()
        (self.reports / "openroad_eval.json").write_text('{"finish__route__hb_via__count__phys":{"value":12}}')
        sample, _ = read_sample(self.record)
        metrics = build_metrics(sample, self.reports)
        self.assertEqual(metrics["timing"]["time_unit"], "ns")
        self.assertEqual(metrics["parasitics_source"], "global_route_estimate")
        self.assertIsNone(metrics["timing"]["setup"]["wns"])
        self.assertIsNone(metrics["timing"]["hold"]["worst_slack"])
        self.assertIsNone(metrics["power_w"])
        self.assertIsNone(metrics["drc_errors"])
        self.assertEqual(metrics["hbt_count"], 12)
        self.assertNotIn("spef", artifacts("6_final", sample["rc"]))
        self.assertIn("spef", artifacts("6_final", "extracted_spef"))
        self.assertEqual(set(artifacts("5_1_grt", sample["rc"])), {"odb", "sdc", "guide"})

    def test_failures_publish_neither_product(self):
        with patch.dict(os.environ, self.env):
            self.capture("stage", "5_route")
            with self.assertRaisesRegex(ValueError, "duplicate"):
                publish("4_cts")
            self.capture()
            (self.results / "4_cts.odb").write_bytes(b"")
            with self.assertRaisesRegex(ValueError, "artifact"):
                publish("4_cts")
        self.assertFalse(self.metrics.exists())
        self.assertFalse(self.manifest.exists())
        self.assertTrue(self.marker.exists())

    def test_f3dgr_records_portable_route_without_weakening_native_route(self):
        self.record = self.objects / ".5_route.record"
        (self.results / "5_route.incomplete").touch()
        for ext in ("def", "v", "sdc"):
            (self.results / f"5_route.{ext}").write_text(ext)
        self.fields.update(stage="5_route", input="4_cts.def", input_sdc="4_cts.sdc", drc="0")
        self.fields.update(target="ord-route-detail", rc="global_route_estimate")
        self.capture()
        with patch.dict(os.environ, {**self.env, "PIN3D_RECORD_TARGET": "ord-route-detail"}):
            with self.assertRaisesRegex(ValueError, "5_route.odb"):
                publish("5_route")
        self.fields.update(target="ord-route-f3dgr", rc="extracted_spef")
        self.capture()
        with patch.dict(os.environ, {**self.env, "PIN3D_RECORD_TARGET": "ord-route-f3dgr"}):
            publish("5_route")
        doc = json.loads((self.results / "5_route.manifest.json").read_text())
        self.assertEqual(set(doc["artifacts"]), {"def", "v", "sdc"})
        self.assertEqual(doc["inputs"]["design"], "4_cts.def")
        metrics = json.loads((self.reports / "5_route.metrics.json").read_text())
        self.assertEqual(metrics["parasitics_source"], "extracted_spef")
        self.assertEqual(metrics["drc_errors"], 0)

    def test_switches_are_independent(self):
        for manifest, metrics, skip in ((0, 1, 0), (1, 0, 0), (1, 1, 1)):
            self.capture()
            with patch.dict(os.environ, self.env, WRITE_CHECKPOINT_MANIFEST=str(manifest),
                            WRITE_STAGE_METRICS=str(metrics), SKIP_REPORT_METRICS=str(skip)):
                publish("4_cts")
            self.assertEqual(self.manifest.exists(), bool(manifest))
            self.assertEqual(self.metrics.exists(), bool(metrics and not skip))
            self.metrics.unlink(missing_ok=True)
            self.manifest.unlink(missing_ok=True)

    def test_make_retry_discards_old_sidecars_even_when_disabled(self):
        old = [self.manifest, self.metrics, self.results / "6_final.manifest.json", self.reports / "6_final.metrics.json"]
        for path in old + [self.results / "6_final.odb", self.record]:
            path.write_text("stale")
        env = dict(PATH=os.environ["PATH"], FLOW_HOME=str(ROOT), GENUS_EXE="", INNOVUS_EXE="",
                   STA_EXE="", YOSYS_EXE="", RESULTS_DIR=str(self.results), REPORTS_DIR=str(self.reports),
                   OBJECTS_DIR=str(self.objects), WORK_HOME=str(self.root), OPENROAD_EXE="true", PYTHON_EXE=sys.executable)
        cmd = ["make", "-s", "ord-cts-post", "DESIGN_CONFIG=designs/nangate45_3D/gcd/config.mk"]
        # A zero-exit stub with no fresh Tcl capture must not pass with default reporting.
        result = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Cannot publish", result.stderr)
        self.assertTrue(self.marker.exists())
        self.assertTrue((self.results / "6_final.incomplete").exists())
        self.assertFalse(any(path.exists() for path in old))
        self.metrics.write_text("old")
        subprocess.run([*cmd, "WRITE_CHECKPOINT_MANIFEST=0", "SKIP_REPORT_METRICS=1"],
                       cwd=ROOT, env=env, capture_output=True, check=True)
        self.assertFalse(self.marker.exists())
        self.assertFalse(self.metrics.exists())
