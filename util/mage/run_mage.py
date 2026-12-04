"""Run the MAGE core workflow for a database exported by the macro stage."""
import argparse
import csv
import hashlib
import importlib.util
import json
import math
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time

from placement_io import read_placement, validate


def save_json(path, value):
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(json.dumps(value, indent=2) + "\n", encoding="utf-8")
    temporary.replace(path)


def run_process(command, directory, log, timeout, prompt=None):
    environment = dict(os.environ)
    environment["PATH"] = str(Path(sys.executable).parent) + os.pathsep + environment.get("PATH", "")
    environment.setdefault("MPLCONFIGDIR", str(directory / ".mplconfig"))
    with log.open("w", encoding="utf-8") as stream:
        process = subprocess.Popen(
            command, cwd=directory, stdin=subprocess.PIPE if prompt else subprocess.DEVNULL,
            stdout=stream, stderr=subprocess.STDOUT, start_new_session=True, env=environment,
        )
        try:
            process.communicate(prompt.encode("utf-8") if prompt else None, timeout=timeout)
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()
    if process.returncode:
        raise RuntimeError("Command exited with %s; inspect %s" % (process.returncode, log))


def fingerprint(paths):
    result = {}
    for path in sorted(paths):
        digest = hashlib.sha256()
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        result[path.name] = digest.hexdigest()
    return result


def check_audit(path):
    audit = json.loads(path.read_text(encoding="utf-8"))
    coverage = audit.get("coverage_audit", {})
    if (audit.get("all_pass") is not True or audit.get("failed") != 0
            or audit.get("passed") != 26 or len(audit.get("checks", {})) != 26
            or coverage.get("missing_keys") != []
            or coverage.get("expected_checks") != 26
            or coverage.get("actual_checks") != 26):
        raise RuntimeError("MAGE's complete 26-check audit did not pass: " + str(path))
    return audit


def prepare_prompt(mage, data, run, design, channel):
    text = (mage / "prompts/MAIN.md").read_text(encoding="utf-8")
    fields = {
        "Design": design, "Design Dir": str(data), "Output Dir": str(run),
        "Prompt Dir": str(mage / "prompts"), "Corpus Dir": str(mage / "corpus"),
        "Channel Width": str(channel), "Input Context": "NONE",
    }
    for key, value in fields.items():
        text, count = re.subn(
            r"^(" + re.escape(key) + r":\s*).*$", lambda match: match[1] + value,
            text, count=1, flags=re.MULTILINE,
        )
        if count != 1:
            raise RuntimeError("MAGE MAIN.md configuration field missing: " + key)
    return text + """

## OpenROAD tier placement

Complete MAGE's single-candidate core workflow, including its independent audit.
Use the available agent runtime's independent-agent tools for the expert roles.
Physical evaluation continues in the calling OpenROAD flow after you finish.
The data is exported from the CURRENT loaded database. All coordinates are
unscaled microns. openroad_metadata.json defines the core, tier, database units
and allowed orientations. Keep macro identifiers, including literal backslashes,
exactly as written in the CSV. Use brace quoting in macro_placement.tcl.
fixed_anchors.csv lists nonphysical connectivity endpoints from the other tier.
They remain fixed in inst/net data. They are not IO pins, obstacles or movable
groups. The original macro coordinates are a warm start, not a solved placement.
The calling flow requires the configured Channel Width between every pair of
macros, including macros in a common group. Leave additional routing-pitch margin
for native snapping. Only R0, MX, MY and R180 orientations are supported.
Use the actual canonical validator inventory (26 checks in this pinned version).
The MAIN.md workflow's documented correction iterations apply to failed audits.
Write macro_placement.tcl in the documented place_macro name x y orient format,
and preserve the independent validation_audit.json plus phase-5 JSON artifacts.
Write only in Output Dir. Do not modify the exported data, MAGE prompts, source
code, constraints, technology files, authentication or other experiment runs.
"""


def check_channels(placements, macros, channel):
    boxes = []
    for name, (x, y, orient) in placements.items():
        row = macros[name]
        right, top = x + float(row["Width"]), y + float(row["Height"])
        for other, ox, oy, oright, otop in boxes:
            horizontal = max(ox - right, x - oright)
            vertical = max(oy - top, y - otop)
            if max(horizontal, vertical) + 1e-9 < channel:
                raise ValueError("Insufficient macro channel: %s / %s" % (name, other))
        boxes.append((name, x, y, right, top))


def agent_command(installation):
    override = os.environ.get("MAGE_AGENT_COMMAND")
    if override:
        command = shlex.split(override)
    elif (installation / "agent-config.json").is_file():
        configuration = json.loads((installation / "agent-config.json").read_text(encoding="utf-8"))
        command = configuration.get("agent_command")
    else:
        installed = installation / "bin/codex"
        executable = str(installed) if installed.is_file() else shutil.which("codex")
        if not executable:
            raise RuntimeError("MAGE agent runtime missing; run util/install_mage.py or configure MAGE_AGENT_COMMAND")
        command = [executable, "exec", "--json", "--skip-git-repo-check",
                   "-c", 'approval_policy="never"', "--sandbox", "workspace-write", "-"]
    if not isinstance(command, list) or not command or any(not isinstance(arg, str) for arg in command):
        raise ValueError("MAGE agent command must be a nonempty argument list")
    return command


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--data-dir", required=True, type=Path)
    parser.add_argument("--run-root", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--design", required=True)
    parser.add_argument("--channel-width", required=True, type=float)
    args = parser.parse_args()
    if not math.isfinite(args.channel_width) or args.channel_width < 0:
        parser.error("channel width must be a finite, nonnegative distance in microns")
    if sys.version_info < (3, 9):
        parser.error("MAGE requires Python 3.9 or newer")
    root = Path(__file__).resolve().parents[2]
    mage = Path(os.environ.get("MAGE_HOME", root / "third_party/MAGE")).resolve()
    if not (mage / "prompts/MAIN.md").is_file():
        raise RuntimeError("Initialize MAGE with git submodule update --init third_party/MAGE")
    for package in ("numpy", "matplotlib"):
        if importlib.util.find_spec(package) is None:
            raise RuntimeError("Missing MAGE Python package %s; run util/install_mage.py" % package)
    installation = root.parent / "ORFS-Research/tools/install/mage"
    command = agent_command(installation)
    timeout = int(os.environ.get("MAGE_TIMEOUT_SECONDS", "5400"))
    if timeout <= 0:
        raise ValueError("MAGE_TIMEOUT_SECONDS must be positive")
    data = args.data_dir.resolve()
    args.run_root.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="generate-", dir=args.run_root)).resolve()
    state = {"state": "running", "design": args.design, "data_dir": str(data),
             "run_dir": str(run), "command": command, "started_at": time.time(),
             "channel_width_um": args.channel_width,
             "input_sha256": fingerprint(list(data.glob("*.csv")) + [data / "openroad_metadata.json"]),
             "mage_prompt_sha256": fingerprint(list((mage / "prompts").glob("*.md"))
                                                + list((mage / "prompts").glob("*.py")))}
    save_json(run / "run.json", state)
    try:
        (run / "MAIN.md").write_text(
            prepare_prompt(mage, data, run, args.design, args.channel_width), encoding="utf-8",
        )
        run_process(command, run, run / "agent.log", timeout,
                    "Read MAIN.md and complete its MAGE workflow.\n")
        audit = run / "macro_place/validation_audit.json"
        if not audit.is_file():
            audit = run / "validation_audit.json"
        check_audit(audit)
        shutil.copyfile(audit, run / "agent-validation-audit.json")
        run_process([sys.executable, str(mage / "prompts/validate_placement.py"),
                     str(data), str(run), str(args.channel_width)], run,
                    run / "canonical-validation.log", timeout)
        audit = run / "macro_place/validation_audit.json"
        check_audit(audit)
        with (data / (args.design + "_macro.csv")).open(encoding="utf-8") as stream:
            macros = {row["Name"]: row for row in csv.DictReader(stream)}
        placement = read_placement(run / "macro_placement.tcl", set(macros))
        placements, meta = validate(data, args.design, placement)
        check_channels(placements, macros, args.channel_width)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        temporary = args.output.with_suffix(".tmp")
        with temporary.open("w", encoding="utf-8", newline="") as stream:
            writer = csv.writer(stream, delimiter="\t", lineterminator="\n")
            writer.writerow(["Name", "X", "Y", "Orient"])
            for name in sorted(placements):
                writer.writerow([name, *placements[name]])
        current_inputs = fingerprint(list(data.glob("*.csv")) + [data / "openroad_metadata.json"])
        if current_inputs != state["input_sha256"]:
            temporary.unlink()
            raise RuntimeError("MAGE input files changed during generation")
        temporary.replace(args.output)
        state.update(state="passed", output=str(args.output.resolve()),
                     macros=len(placements), tier=meta["tier"])
    except BaseException as error:
        state.update(state="failed", error=str(error))
        raise
    finally:
        state["finished_at"] = time.time()
        save_json(run / "run.json", state)
    print(json.dumps(state), flush=True)


if __name__ == "__main__":
    main()
