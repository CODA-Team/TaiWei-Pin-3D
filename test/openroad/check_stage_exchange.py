#!/usr/bin/env python3
"""Round-trip every external stage using single-threaded, isolated Nangate45 GCD."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from util.handoff_stages import FLOORPLAN, INSERTABLE, PLACEMENT, STAGES

PLATFORM, DESIGN = "nangate45_3D", "gcd"
CASE = Path(PLATFORM) / DESIGN


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("seed", type=Path, help="Existing mapped GCD results directory")
    parser.add_argument("work", type=Path, help="New scratch directory outside the checkout")
    args = parser.parse_args()
    work = args.work.resolve()
    if ROOT == work or ROOT in work.parents:
        parser.error("use a new work directory outside the checkout")
    work.mkdir()
    results = work / "results" / CASE
    native = results / "native"
    native.mkdir(parents=True)
    for name in ("1_synth.sdc", "gcd_3D.fp.v", "partition.txt"):
        shutil.copyfile(args.seed / name, native / name)
    # The relative GP initializer now requires the placed 2D seed when a
    # partition is supplied. Never silently reuse a stale/incomplete one.
    stem = "2_3_physical_synth"
    if any((args.seed / (stem + ext)).exists() for ext in (".incomplete", ".odb.stale")):
        parser.error("incomplete 2D seed")
    seed = args.seed / (stem + ".odb")
    if not seed.exists():
        seed = seed.with_suffix(".def")
    shutil.copyfile(seed, native / seed.name)
    env = dict(os.environ, FLOW_HOME=str(ROOT), WORK_HOME=str(work), NUM_CORES="1",
               SKIP_STAGE_IMAGES="1", PIN3D_IO_FEEDBACK="0", SKIP_REPORT_METRICS="0")
    for key in ("RESULTS_DIR", "OBJECTS_DIR", "LOG_DIR", "REPORTS_DIR", "MAKEFLAGS", "MAKEOVERRIDES"):
        env.pop(key, None)

    def run(name, *args):
        log = work / f"{name}.log"
        with log.open("w") as fh:
            result = subprocess.run(args, cwd=ROOT, env=env, stdout=fh, stderr=subprocess.STDOUT)
        if result.returncode:
            sys.exit(f"Failed {name}. Inspect {log}\n{log.read_text()[-1200:]}")

    def make(variant, target):
        run(f"{variant}-{target}", "make", "-s", f"DESIGN_CONFIG=designs/{CASE}/config.mk",
            f"FLOW_VARIANT={variant}", target)

    for target in ("ord-3d-floorplan", "ord-3d-io", "ord-place-macro-upper",
                   "ord-place-macro-bottom", "ord-3d-pdn-only", "ord-placement",
                   "ord-cts", "ord-cts-post", "ord-route", "ord-final"):
        make("native", target)
    print("Native GCD flow passed", flush=True)
    exchange = [sys.executable, "util/stage_exchange.py", "--repo-root", str(work)]
    for key, stage in STAGES.items():
        bundle = work / key
        run(f"{key}-export", *exchange, "export", "--platform", PLATFORM, "--design", DESIGN,
            "--stage", key, "--source", "native", "--bundle", bundle)
        # A geometric edit needs only DEF. Other stages can change the
        # netlist. TaiWei carries the source SDC into every checkpoint.
        extensions = ("def",) if key in FLOORPLAN | PLACEMENT else ("def", "v")
        for ext in extensions:
            name = f"{stage.output_stem}.{ext}"
            shutil.copyfile(native / name, bundle / "output" / name)
        run(f"{key}-import", *exchange, "import", "--bundle", bundle, "--variant", key,
            "--physical", "--equivalence-script", "util/yosys_equivalence.py")
        expected = {f"{stage.output_stem}.{ext}" for ext in ("def", "v", "sdc")}
        if {p.name for p in (results / key).iterdir()} != expected:
            sys.exit(f"{key} imported unexpected files")
        make(key, stage.resume)
        print(f"PASS {key} -> {stage.resume}", flush=True)

    for name in INSERTABLE:
        variant = "after-" + name
        run(variant, "make", "-s", "external-after", f"AFTER={name}", f"DESIGN_CONFIG=designs/{CASE}/config.mk",
            "SOURCE_VARIANT=native", f"FLOW_VARIANT={variant}", "EXTERNAL_TOOL=./util/example_design_opt.py",
            "EQUIVALENCE_SCRIPT=util/yosys_equivalence.py")
        make(variant, STAGES[name].resume)
        print(f"PASS {variant} -> {STAGES[name].resume}", flush=True)
    make("after-cts", "ord-route-detail")
    make("after-cts", "ord-final")

    # Both routed views describe the same design, so compare in both
    # directions to catch any numerical difference, including improvements.
    (work / "test").symlink_to(ROOT / "test", target_is_directory=True)
    for candidate, reference in (("route", "native"), ("native", "route"),
                                 ("after-cts", "native"), ("native", "after-cts")):
        run(f"{candidate}-vs-{reference}", sys.executable, "util/compare_eval_baselines.py",
            "--repo-root", work, "--tech", PLATFORM, "--case", DESIGN,
            "--ord-flow-variant", candidate, "--reference-variant", reference)
    ev = json.loads((work / "reports" / CASE / "route/openroad_eval.json").read_text())
    print(f"PASS {sum(not key.startswith('_') for key in ev)} final metrics. Logs and receipts in {work}")


if __name__ == "__main__":
    main()
