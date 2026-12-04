import json
import os
import runpy
import subprocess
import sys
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

memory = {"attributes": {}, "type": "$mem_v2", "parameters": {"SIZE": "1000000000000", "WIDTH": "1000"}}
design = scratch / "synth.json"
design.write_text(json.dumps({"modules": {"top": {"attributes": {}, "cells": {"ram0": memory}}}}))
for limit, rc in [(32768, 0), (32767, 1)]:
    result = subprocess.run([sys.executable, str(root / "scripts_openroad/mem_dump.py"), str(design),
                             "--max-bits", str(limit)], text=True, capture_output=True)
    assert result.returncode == rc and "32768" in result.stdout, result
    if rc:
        assert "top.ram0 has 32768 bits" in result.stderr, result
print("RAM_SIZE_LIMIT_PASS")
