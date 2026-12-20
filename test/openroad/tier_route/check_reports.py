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
# A capped marker list is not a count, and only completed legacy logs are evidence.
for state, expected in (("native", 0), ("interrupted", None), ("completed", 4), ("markers", None)):
    if state == "interrupted":
        count.unlink()
    elif state == "completed":
        with log.open("a") as stream:
            stream.write("write_sdc ./results/5_route.sdc\n")
    elif state == "markers":
        log.unlink()
    metrics = payload(root, scratch, scratch, scratch)
    key = "finish__route__drc_errors"
    if expected is None:
        assert key not in metrics and key in metrics["_missing_metrics"], metrics
    else:
        assert metrics[key]["value"] == expected, metrics
    command = 'source $::env(SCRIPTS)/final_util.tcl\nset ::env(LOG_DIR) $::env(TEST_TMPDIR)\nputs [_count_route_drc_violations $::env(TEST_TMPDIR)/5_route_drc.rpt]\n'
    out = subprocess.run(["tclsh"], input=command, text=True, capture_output=True, check=True)
    assert not out.stderr and out.stdout.strip() == ("" if expected is None else str(expected)), out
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
