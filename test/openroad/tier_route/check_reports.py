import os
import runpy
import subprocess
from pathlib import Path

root = Path(os.environ["SCRIPTS"]).parent
scratch = Path(os.environ["TEST_TMPDIR"])
payload = runpy.run_path(str(root / "util/extract_eval_metrics.py"))["build_openroad_payload"]
report, log = scratch / "5_route_drc.rpt", scratch / "5_2_route.log"
report.write_text("violation type: Short\n")
log.write_text("[INFO DRT-0199] Number of violations = 9.\n[INFO DRT-0199] Number of violations = 4.\n")
count = scratch / "5_route_drc_count.txt"
count.write_text("0\n")
for expected, remove in [(0, count), (4, log), (1, report)]:
    metrics = payload(root, scratch, scratch, scratch)
    assert metrics["finish__route__drc_errors"]["value"] == expected, metrics
    command = 'source $::env(SCRIPTS)/final_util.tcl\nset ::env(LOG_DIR) $::env(TEST_TMPDIR)\nputs [_count_route_drc_violations $::env(TEST_TMPDIR)/5_route_drc.rpt]\n'
    out = subprocess.run(["tclsh"], input=command, text=True, capture_output=True, check=True)
    assert out.stdout.strip() == str(expected), out
    remove.unlink()
print("DRC_METRICS_PASS")
