"""Check re-extraction after OpenROAD and Innovus evaluate one variant."""

import runpy
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
metrics = runpy.run_path(str(ROOT / "util/extract_eval_metrics.py"))
OPENROAD = """=== OpenROAD Pin3DFlow – Final Metrics ===
WNS                 -4
TNS                 -10
Total Power         0.006
"""
INNOVUS = """=== Cadence Pin3DFlow – Final Metrics (postRoute) ===
WNS (ns)            -0.02
TNS (ns)            -0.05
Total Power         7.5
"""


class FinalSummaryTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.ord = self.root / "openroad_final_summary.txt"
        self.cds = self.root / "innovus_final_summary.txt"
        self.legacy = self.root / "final_summary.txt"

    def openroad_metrics(self):
        return metrics["build_openroad_payload"](ROOT, self.root, self.root, self.root)

    def test_both_evaluators_prefer_their_own_summary(self):
        self.legacy.write_text(OPENROAD.replace("0.006", "999"))
        self.ord.write_text(OPENROAD)
        self.cds.write_text(INNOVUS)
        ord_eval = self.openroad_metrics()
        cds_eval = metrics["build_innovus_payload"](self.cds)
        for result, path, wns, power in (
            (ord_eval, self.ord, -4, 0.006),
            (cds_eval, self.cds, -0.02, 7.5),
        ):
            self.assertEqual(result["_meta"]["summary_path"], str(path))
            self.assertEqual(result["finish__timing__setup__ws"]["value"], wns)
            self.assertEqual(result["finish__power__total"]["value"], power)

    def test_only_identified_openroad_legacy_reports_are_discovered(self):
        self.legacy.write_text(OPENROAD)
        self.assertEqual(self.openroad_metrics()["_meta"]["summary_path"], str(self.legacy))
        (self.root / "6_finish.rpt").write_text("wns max -3\nTotal 1 2 3 0.002\n")
        (self.root / "cross_tier_nets.list").write_text("Total Cross-Tier Nets: 777\n")
        (self.root / "cross_tier_nets.summary.rpt").write_text("cross_tier_all 12\n")
        for text in (INNOVUS, "Total Power 999\n"):
            self.legacy.write_text(text)
            result = self.openroad_metrics()
            self.assertEqual(result["finish__timing__setup__ws"]["value"], -3)
            self.assertEqual(result["finish__power__total"]["value"], 0.002)
            self.assertNotIn("finish__route__cross_tier_nets__all", result)

    def test_logical_crossings_are_independent_of_io_and_physical_vias(self):
        for report in (
            "Cross-Tier Nets 3\nSame-Tier IO Nets 17\n",
            "Inter-Tier Nets 3\nCross-Tier Nets (All) 20\n",
            "Cross-Tier Nets (U/B bridge) 3\nCross-Tier Nets (All) 20\n",
            "Upper_Bottom 1\nUpper_Bottom_IO 2\nUpper_IO 10\nBottom_IO 7\nUnknown_Tier 4\n",
        ):
            report += "HB VIA Count (Phys) 11\n"
            self.ord.write_text(OPENROAD + report)
            self.cds.write_text(INNOVUS + report)
            for data in (self.openroad_metrics(), metrics["build_innovus_payload"](self.cds)):
                self.assertEqual(data["finish__route__cross_tier_nets__all"]["value"], 3)
                self.assertEqual(data["finish__route__inter_tier_nets"]["value"], 3)
                self.assertEqual(data["finish__route__hb_via__count__phys"]["value"], 11)

    def test_mismatched_report_is_rejected(self):
        self.legacy.write_text(OPENROAD)
        with self.assertRaisesRegex(ValueError, "Expected Innovus"):
            metrics["build_innovus_payload"](self.legacy)
        self.ord.write_text(INNOVUS)
        with self.assertRaisesRegex(ValueError, "Expected OpenROAD"):
            self.openroad_metrics()

    def test_labels_match_exactly(self):
        self.cds.write_text(INNOVUS + "Upper_Bottom_IO 17\nUpper_Bottom 3\n")
        extract = metrics["extract_summary_label"]
        self.assertIsNone(extract(self.cds, "WNS"))
        self.assertEqual(extract(self.cds, "Upper_Bottom"), 3)
