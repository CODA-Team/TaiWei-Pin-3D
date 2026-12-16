"""Exercise the native report contract with text fixtures and Tcl stubs only."""

import json
import runpy
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "util/extract_eval_metrics.py"
metrics = runpy.run_path(str(SCRIPT))
validate = metrics["validate_openroad_payload"]
SUMMARY = """=== OpenROAD Pin3DFlow – Final Metrics ===
Core Area 250
StdCell Area 50.125
Macro Area 0
Wire Length 210.33
Cross-Tier Nets 2
HB VIA Count (Phys) 4
DRC Violations 0
FEP Violations 0
ERC Total (sum) 7
WNS 0
TNS 0
"""
FINISH = """Time Unit 1ns
unconstrained endpoint count 3
unclocked register/latch pin count 1
tns max 0
wns max 0
worst slack max 0.02
tns min -0.000100
wns min -0.000100
worst slack min -0.000100
  -0.010200 setup skew
   0.002000 setup skew
   0.001000 hold skew
max slew violation count 1
max fanout violation count 2
max cap violation count 4
setup violation count 0
hold violation count 1
Corner: slow    Input voltage: 1.1 V
Group (W)             Internal Switching Leakage Total Share
Total                 1e-3 2e-3 1e-4 3.1e-3 100.0%
Corner: fast    Input voltage: 1.1 V
Total                 1 2 3 6 100.0%
"""
DRC = "finish__route__drc_errors"
HOLD = "finish__timing__hold__violations"
SETUP = "finish__timing__setup__"


class EvalMetricsTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.finish = self.root / "6_finish.rpt"
        self.finish.write_text(FINISH)
        self.summary = self.root / "openroad_final_summary.txt"
        self.summary.write_text(SUMMARY)
        self.drc = self.root / "5_route_drc_count.txt"
        self.drc.write_text("0\n")

    def extract(self, unit=None):
        return metrics["build_openroad_payload"](ROOT, self.root, self.root, self.root, time_unit=unit)

    def tcl(self, body):
        script = self.root / "run.tcl"
        script.write_text("set root [lindex $argv 0]\nset ::env(LOG_DIR) [pwd]\n" + body)
        run = subprocess.run(["tclsh", str(script), str(ROOT)], cwd=self.root, text=True, capture_output=True)
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        return run.stdout.strip()

    def test_signed_timing_native_units_and_first_power_corner(self):
        data = self.extract()
        self.assertEqual(validate(data), [])
        self.assertEqual(data[SETUP + "ws"]["value"], 0)
        self.assertEqual(data[SETUP + "worst_slack"]["value"], 0.02)
        self.assertEqual(data[HOLD], {"value": 1, "compare": "<="})
        self.assertEqual(data["finish__timing__hold__tns"]["value"], -0.0001)
        self.assertEqual(data["finish__timing__unconstrained_endpoints"]["value"], 3)
        self.assertEqual(data["finish__timing__unclocked_register_pins"]["value"], 1)
        self.assertEqual(data["finish__erc__max_fanout__violations"]["value"], 2)
        self.assertEqual(data["finish__power__total"]["value"], 0.0031)
        meta = data["_meta"]
        self.assertEqual(meta["power_corner"], "slow")
        self.assertEqual(meta["power_components_W"]["internal"], 0.001)
        self.assertEqual(meta["max_abs_clock_skew"], {"unit": "ns", "setup": 0.0102, "hold": 0.001})
        self.assertEqual(meta["units"][HOLD], "count")
        self.assertEqual(meta["units"][SETUP + "ws"], "ns")
        self.assertEqual(meta["units"]["finish__route__wirelength"], "um")
        self.assertEqual(meta["units"]["finish__power__total"], "W")
        with self.assertRaisesRegex(ValueError, "conflicts"):
            self.extract("ps")

    def test_archive_keeps_hold_count_but_never_synthesizes_hold_slack(self):
        archive = "\n".join(s for s in FINISH.splitlines() if " min " not in s and
                            not s.startswith(("Time Unit", "unconstrained", "unclocked")))
        self.finish.write_text(archive)
        self.assertTrue(validate(self.extract()))
        data = self.extract("ps")
        self.assertEqual(validate(data), [])
        self.assertEqual(data[HOLD]["value"], 1)
        self.assertNotIn("finish__timing__hold__tns", data)
        self.assertNotIn("finish__timing__unconstrained_endpoints", data)
        self.assertEqual(data["_meta"]["units"][SETUP + "ws"], "ps")
        self.finish.write_text(archive + "\nwns min 0\n")
        self.assertTrue(validate(self.extract("ps")))

    def test_incomplete_or_corrupt_finish_is_never_a_clean_result(self):
        for text in ("", FINISH.replace("hold violation count 1", ""),
                     FINISH.replace("unconstrained endpoint count 3", "unconstrained endpoint count N/A"),
                     FINISH.replace("unclocked register/latch pin count 1", ""),
                     FINISH.replace("max cap violation count 4", "max cap violation count 4.5"),
                     FINISH.replace("tns min -0.000100", "tns min NaN"),
                     FINISH.replace("wns max 0", "wns max -0.5"),
                     FINISH.replace("Time Unit 1ns", "Time Unit 100ps")):
            with self.subTest(report=text[:28]):
                self.finish.write_text(text)
                self.assertTrue(validate(self.extract()))
        self.finish.write_text(FINISH)
        for key, value in ((HOLD, True), (DRC, -1), ("finish__erc__violations", 0)):
            data = self.extract()
            data[key]["value"] = value
            self.assertTrue(validate(data))

    def test_def_drc_requires_completed_recheck_and_no_markers(self):
        status = self.root / "6_def_drc_status.txt"
        markers = self.root / "6_def_drc.rpt"
        # A stale old count cannot stand in for an imported DEF recheck.
        for text in ["unknown", "DRT markers 1", "DRT clean"]:
            status.write_text(text)
            self.assertIn(DRC, self.extract()["_missing_metrics"])
        markers.write_text("violation")
        self.assertIn(DRC, self.extract()["_missing_metrics"])
        markers.write_text("")
        payload = self.extract()
        self.assertEqual(payload[DRC]["value"], 0)
        self.assertEqual(payload["_meta"]["drc_source"], "drt::check_drc")

    def test_missing_drc_interrupted_logs_and_marker_limits(self):
        self.drc.unlink()
        route_log = self.root / "5_2_route.log"
        route_log.write_text("[INFO DRT-0199] Number of violations = 0.\nTotal number of vias = 88.\n")
        for markers in ("", "violation type: Short\n"):
            (self.root / "5_route_drc.rpt").write_text(markers)
            self.assertIn(DRC, self.extract()["_missing_metrics"])
            self.assertNotIn("route_via_count", self.extract()["_meta"])
            result = self.tcl("""source $root/scripts_openroad/final_util.tcl
puts [_metric_or_na [_count_route_drc_violations 5_route_drc.rpt]]
""")
            self.assertEqual(result, "N/A")
        route_log.write_text(route_log.read_text() + "[INFO DRT-0199] Number of violations = 12.\n"
                             "Total number of vias = 115.\nwrite_sdc ./r/5_route.sdc\n")
        self.assertEqual(self.extract()[DRC]["value"], 12)
        self.assertEqual(self.extract()["_meta"]["route_via_count"], 115)
        self.drc.write_text("13\n")
        self.assertEqual(self.extract()[DRC]["value"], 13)
        self.drc.write_text("0\n14\n")
        self.assertNotIn(DRC, self.extract())

    def test_strict_cli_rejects_missing_data_before_writing(self):
        output = self.root / "openroad_eval.json"
        command = [sys.executable, str(SCRIPT), "--strict", "--openroad-log-dir", str(self.root),
                   "--openroad-report-dir", str(self.root), "--openroad-result-dir", str(self.root)]
        self.finish.write_text(FINISH.replace("hold violation count 1", ""))
        run = subprocess.run(command, text=True, capture_output=True)
        self.assertNotEqual(run.returncode, 0)
        self.assertIn(HOLD, run.stderr)
        self.assertFalse(output.exists())
        self.finish.write_text(FINISH)
        subprocess.run(command, check=True, capture_output=True)
        self.assertEqual(validate(json.loads(output.read_text())), [])

    def test_summary_carries_hold_and_marks_missing_native_drc(self):
        self.drc.unlink()
        (self.root / "5_route_drc.rpt").touch()
        self.tcl("""source $root/scripts_openroad/final_util.tcl
proc _collect_openroad_area_metrics {} {return {100 1 0}}
proc _count_hb_vias_from_openroad_db {} {return 3}
_write_openroad_final_summary openroad_final_summary.txt 6_finish.rpt wire.rpt {} 5_route_drc.rpt
""")
        values = metrics["summary_values"](self.summary.read_text())
        self.assertEqual(values["Hold Violations"], 1)
        self.assertEqual(values["Hold WNS"], -0.0001)
        self.assertEqual(values["Setup Worst Slack"], 0.02)
        self.assertEqual(values["Unconstrained Endpoints"], 3)
        self.assertEqual(values["Unclocked Register Pins"], 1)
        self.assertIsNone(values["DRC Violations"])

    def test_finish_producer_reports_setup_and_hold_in_sta_ui_units(self):
        calls = self.tcl("""set ::env(REPORTS_DIR) [pwd]
proc log_cmd args {}
proc env_var_equals args {return 0}
namespace eval sta { proc unit_scale_suffix unit {return 1ps} }
proc check_setup {option operator path} {
  if {$option eq "-no_clock"} { return 1 }
  set fh [open $path a]
  puts $fh "Warning: There are 123 unconstrained endpoints."
  close $fh
  return 0
}
source $root/scripts_openroad/report_metrics.tcl
foreach cmd {report_tns_metric report_worst_slack_metric report_clock_min_period report_fmax_metric
             report_clock_skew_metric report_checks report_power_with_inputs report_design_area
             report_design_area_metrics} {proc $cmd args {}}
foreach cmd {report_tns report_wns report_worst_slack report_clock_skew} {
  proc $cmd args {puts "[lindex [info level 0] 0] $args"}
}
report_metrics 6 finish false true
""")
        self.assertIn("Time Unit 1ps", self.finish.read_text())
        self.assertIn("unconstrained endpoint count 123", self.finish.read_text())
        self.assertIn("unclocked register/latch pin count 0", self.finish.read_text())
        for command in ("report_tns", "report_wns", "report_worst_slack"):
            self.assertIn(f"{command} -min -digits 6 >>", calls)
        self.assertIn("report_clock_skew -hold -digits 6 >>", calls)

    def test_failed_or_unknown_check_setup_cannot_generate_zero(self):
        calls = self.tcl("""proc log_cmd args {}
source $root/scripts_openroad/report_metrics.tcl
proc check_setup {option operator path} {
  set fh [open $path a]
  puts $fh "Warning: There is 1 unclocked register/latch pin."
  close $fh
  return 0
}
puts [_check_setup_count 6_finish.rpt -no_clock {unclocked register/latch pin}]
proc check_setup args {return 0}
puts [_check_setup_count 6_finish.rpt -no_clock {unclocked register/latch pin}]
proc check_setup args {error "unsupported"}
puts [_check_setup_count 6_finish.rpt -no_clock {unclocked register/latch pin}]
""")
        self.assertEqual([s for s in calls.splitlines() if not s.startswith("WARN")], ["1", "N/A", "N/A"])

    def test_innovus_natively_signed_wns_and_explicit_power_unit(self):
        path = self.root / "innovus_final_summary.txt"
        path.write_text("WNS (ns) 0.024\nTotal Power 0.25\nWire Length 12\n")
        power = "finish__power__total"
        self.assertEqual(metrics["build_innovus_payload"](path)["_meta"]["units"][power], "unknown")
        (self.root / "power_Final.rpt").write_text("*\tPower Units = 1mW\n")
        data = metrics["build_innovus_payload"](path)
        self.assertEqual(data["_meta"]["units"][power], "mW")
        self.assertEqual(data[power]["value"], 0.25)
        self.assertEqual(data[SETUP + "ws"]["value"], 0.024)
        self.assertNotIn(HOLD, data)

    def test_innovus_missing_erc_and_wire_length_are_unknown(self):
        script = """set ::env(CADENCE_SCRIPTS_DIR) $root/scripts_cadence
source $::env(CADENCE_SCRIPTS_DIR)/extract_report.tcl
puts [extract_wire_length]
puts [_parse_erc_check_types erc.rpt]
"""
        report = self.root / "erc.rpt"
        report.write_text("REPORT_FAILED: missing command\n")
        self.assertEqual(self.tcl(script), "N/A\nN/A N/A N/A N/A")
        report.write_text("".join(f"Check type : max_{kind}\n No Violations found\n"
                                  for kind in ("transition", "capacitance", "fanout")))
        self.assertEqual(self.tcl(script), "N/A\n0 0 0 0")
