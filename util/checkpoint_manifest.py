"""Publish OpenROAD checkpoint metadata while Make still holds the incomplete marker."""

from __future__ import annotations

from collections import defaultdict
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

if __package__:
    from .stage_exchange import sha256
    from .stage_metrics import build_metrics, number
else:
    from stage_exchange import sha256
    from stage_metrics import build_metrics, number


def provenance(flow, sample):
    # Never infer a checkout from an unrelated ancestor of an exported tree.
    commit = dirty = None
    if (flow / ".git").exists():
        def git(*args):
            return subprocess.check_output(["git", "--no-optional-locks", "-C", flow, *args],
                                           text=True, stderr=subprocess.DEVNULL, timeout=10).strip()
        try:
            commit = git("rev-parse", "HEAD")
            dirty = bool(git("status", "--porcelain", "--untracked-files=normal"))
        except (OSError, subprocess.SubprocessError):
            pass
    # Yosys is not executed by these stages. Identify the configured tool,
    # without claiming that it produced the input or launching it at each step.
    yosys = shutil.which(os.getenv("YOSYS_EXE", "yosys"))
    return dict(pin3d_commit=commit, dirty=dirty, openroad_version=sample["openroad"] or None,
                openroad_executable=sample["executable"],
                configured_yosys=str(Path(yosys).resolve()) if yosys else None)


def read_sample(path):
    fields = path.read_bytes().decode("utf-8").split("\0")
    if len(fields) % 2:
        raise ValueError("Truncated OpenROAD stage record")
    lists = defaultdict(list)
    sample = {}
    for key, value in zip(fields[::2], fields[1::2]):
        if key in {"clock", "period", "corner", "LIB_FILES", "LEF_FILES", "ADDITIONAL_LEFS",
                   "ADDITIONAL_LIBS", "SC_LEF", "SC_LIB_UPPER", "SC_LIB_BOTTOM"} or key.startswith("lib:"):
            lists[key].append(value)
        elif not key or key in sample:
            raise ValueError(f"Invalid or duplicate record key: {key}")
        else:
            sample[key] = value
    if len(lists["clock"]) != len(lists["period"]):
        raise ValueError("Incomplete clock record")
    if sample["time_unit"] in ("1ps", "1ns"):
        sample["time_unit"] = sample["time_unit"][1:]
    return sample, lists


def artifacts(stem, rc, target=None):
    if stem == "5_1_grt":
        return {"odb": stem + ".odb", "sdc": stem + ".sdc", "guide": "route.guide"}
    files = {ext: f"{stem}.{ext}" for ext in ("def", "v", "sdc", "odb")}
    # F3DGR publishes a portable parent-net triple. A DRT database would
    # still contain partitioned nets or temporary HBT instances.
    if stem == "5_route" and target == "ord-route-f3dgr":
        del files["odb"]
    if stem == "6_final" and rc == "extracted_spef":
        files["spef"] = stem + ".spef"
    return files


def build_manifest(sample, lists, files, results):
    flow = Path(os.environ["FLOW_HOME"]).resolve()
    config = {key.lower(): lists[key] for key in ("LEF_FILES", "LIB_FILES", "SC_LEF", "SC_LIB_UPPER",
                                                   "SC_LIB_BOTTOM", "ADDITIONAL_LEFS", "ADDITIONAL_LIBS")}
    config.update({key.lower(): sample.get(key) for key in ("TECH_LEF", "SET_RC_TCL", "RCX_RULES")})
    config.update(design_config=os.environ["PIN3D_DESIGN_CONFIG"], corners=lists["corner"],
                  corner_lib_files={c: lists["lib:" + c] for c in lists["corner"]},
                  clocks=[dict(name=name, period=number(period))
                          for name, period in zip(lists["clock"], lists["period"])],
                  time_unit=sample["time_unit"])
    inputs = dict(design=sample["input"], sdc=sample["input_sdc"], seed=sample.get("seed"))
    hashes = {name: sha256(results / name) for ext, name in files.items() if ext in ("def", "v", "sdc")}
    return dict(artifacts=files, inputs=inputs, configuration=config, sha256=hashes,
                provenance=provenance(flow, sample))


def publish(stem):
    results, reports, objects = (Path(os.environ[key + "_DIR"]) for key in ("RESULTS", "REPORTS", "OBJECTS"))
    marker = results / f"{stem}.incomplete"
    record = objects / f".{stem}.record"
    if not marker.is_file() or record.is_symlink():
        raise ValueError(f"No active checkpoint for {stem}")
    sample, lists = read_sample(record)
    if sample["stage"] != stem or sample["target"] != os.environ["PIN3D_RECORD_TARGET"]:
        raise ValueError(f"Mismatched stage record for {stem}")
    files = artifacts(stem, sample["rc"], sample["target"])
    for name in files.values():
        path = results / name
        if path.is_symlink() or not path.is_file() or not path.stat().st_size:
            raise ValueError(f"Missing or invalid checkpoint artifact: {path}")
    identity = dict(platform=os.environ["WORK_PLATFORM"], design=os.environ["DESIGN_NICKNAME"],
                    variant=os.environ["FLOW_VARIANT"], stage=stem)
    common = dict(schema_version=1, identity=identity, producer=sample["target"])
    if not sample["time_unit"]:
        raise ValueError("Missing STA time unit")
    products = {}
    if os.environ["WRITE_CHECKPOINT_MANIFEST"] == "1":
        products[results / f"{stem}.manifest.json"] = build_manifest(sample, lists, files, results)
    if os.environ["WRITE_STAGE_METRICS"] == "1" and os.getenv("SKIP_REPORT_METRICS") != "1":
        products[reports / f"{stem}.metrics.json"] = build_metrics(sample, reports)
    pending = {}
    try:
        for path, data in products.items():
            with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".stage-", mode="w",
                                             encoding="utf-8", delete=False) as out:
                pending[path] = Path(out.name)
                json.dump({**common, **data}, out, indent=2, sort_keys=True, allow_nan=False)
                out.write("\n")
        for path, tmp in pending.items():
            tmp.replace(path)
        record.unlink()
    finally:
        for tmp in pending.values():
            tmp.unlink(missing_ok=True)


if __name__ == "__main__":
    try:
        publish(sys.argv[1])
    except (OSError, KeyError, ValueError) as exc:
        sys.exit(f"Cannot publish {sys.argv[1]} stage records: {exc}")
