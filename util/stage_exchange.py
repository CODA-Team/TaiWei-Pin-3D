#!/usr/bin/env python3
"""Exchange complete, portable 3D checkpoints with an external point tool."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

if __package__:
    from .handoff_stages import OPTIONAL_VERILOG, STAGES
    from .check_handoff import check_handoff, check_input
else:
    from handoff_stages import OPTIONAL_VERILOG, STAGES
    from check_handoff import check_handoff, check_input


EXTENSIONS = ("def", "v", "sdc")


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=Path, default=Path(__file__).resolve().parents[1],
                        help="Directory containing results/ (native checks use this script's repository)")
    commands = parser.add_subparsers(dest="action", required=True)
    for action, help_text in (
        ("export", "Copy the source triple into a new exchange bundle"),
        ("validate", "Check a completed bundle without publishing"),
        ("import", "Verify and publish a completed bundle into a new variant"),
        ("run", "Export, invoke a tool, verify and publish into a new variant"),
    ):
        sub = commands.add_parser(action, help=help_text, description=help_text)
        sub.add_argument("--bundle", required=True, type=Path)
        if action in ("export", "run"):
            sub.add_argument("--platform", required=True)
            sub.add_argument("--design", required=True)
            sub.add_argument("--source", required=True, help="Source variant")
            sub.add_argument("--stage", choices=STAGES, required=True)
        if action in ("run", "import"):
            sub.add_argument("--variant", required=True, help="Unused destination variant")
        if action != "export":
            sub.add_argument("--physical", action="store_true", help="Enable OpenROAD physical checks")
            sub.add_argument("--equivalence-script", type=Path, metavar="PATH",
                             help="Also require PATH INPUT_DIR INPUT_STEM OUTPUT_DIR OUTPUT_STEM to exit 0")
        if action == "run":
            sub.add_argument("command", nargs=argparse.REMAINDER,
                             help="-- executable [args ...], with optional {input} and {output} placeholders")
    args = parser.parse_args()
    if args.action == "run":
        if args.command[:1] == ["--"]:
            args.command.pop(0)
        if not args.command:
            parser.error("run needs a command after --")
    return args


def flow_name(value):
    if not isinstance(value, str) or not re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_+.\-]*", value):
        raise ValueError(f"Invalid flow name: {value!r}")
    return value


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def checkpoint(directory, stem, *, exact=False, optional=()):
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError(f"Expected a checkpoint directory: {directory}")
    if os.path.lexists(directory / f"{stem}.incomplete"):
        raise ValueError(f"Incomplete checkpoint: {directory / stem}")
    if exact:
        extra = {p.name for p in directory.iterdir()} - {f"{stem}.{ext}" for ext in EXTENSIONS}
        if extra:
            raise ValueError(f"Unexpected files in {directory}: {sorted(extra)}")
    hashes = {}
    for ext in EXTENSIONS:
        name = f"{stem}.{ext}"
        path = directory / name
        # A broken link or an empty file is a failed output, never an omission.
        if ext in optional and not os.path.lexists(path):
            continue
        if path.is_symlink() or not path.is_file() or not path.stat().st_size:
            raise ValueError(f"Expected a nonempty regular file: {path}")
        hashes[name] = sha256(path)
    return hashes


def copy_files(src, dst, names):
    dst.mkdir()
    for name in names:
        shutil.copyfile(src / name, dst / name)


def prepare_output(src, dst, payload, meta):
    """Assemble a complete checkpoint without editing the tool's raw output."""
    stem = meta["output_stem"]
    optional = ("v", "sdc") if meta["stage"] in OPTIONAL_VERILOG else ("sdc",)
    expected = checkpoint(dst, stem, exact=True, optional=optional)
    copy_files(dst, payload, expected)

    inherited = []
    for ext in optional:
        name = f"{stem}.{ext}"
        if name not in expected:
            original = f"{meta['input_stem']}.{ext}"
            shutil.copyfile(src / original, payload / name)
            expected[name] = meta["input_sha256"][original]
            inherited.append(name)

    if expected[stem + ".sdc"] != meta["input_sha256"][meta["input_stem"] + ".sdc"]:
        raise ValueError("SDC changed. Omit it to reuse the original constraints.")
    if checkpoint(payload, stem, exact=True) != expected:
        raise ValueError("Checkpoint changed while preparing the output")
    return expected, inherited


def fresh_destination(root, case, variant, bundle):
    relative = case / flow_name(variant)
    for name in ("results", "objects", "logs", "reports"):
        path = root / name / relative
        if path in bundle.parents or path == bundle:
            raise ValueError("Keep the bundle outside the destination variant")
        if os.path.lexists(path) or any(p.is_symlink() for p in path.parents if root in p.parents):
            raise ValueError(f"Use a fresh variant under real directories: {path}")
    return root / "results" / relative


def write_json(path, data):
    with path.open("x", encoding="utf-8") as out:
        json.dump(data, out, indent=2, sort_keys=True)
        out.write("\n")


def invoke(bundle, stage, command):
    # A tool can fail after writing files. Only a successful exit clears this marker.
    marker = bundle / "run.incomplete"
    marker.touch(exist_ok=False)
    src, dst = bundle / "input", bundle / "output"
    argv = [arg.replace("{input}", str(src)).replace("{output}", str(dst)) for arg in command]
    before, after = src / stage.input_stem, dst / stage.output_stem
    env = dict(os.environ,
               DEF_IN=f"{before}.def", V_IN=f"{before}.v", SDC_IN=f"{before}.sdc",
               DEF_OUT=f"{after}.def", V_OUT=f"{after}.v",
               TAIWEI_INPUT_DIR=str(src), TAIWEI_OUTPUT_DIR=str(dst),
               TAIWEI_INPUT_STEM=stage.input_stem, TAIWEI_OUTPUT_STEM=stage.output_stem)
    log = bundle / "tool.log"
    with log.open("xb") as out:
        result = subprocess.run(argv, env=env, stdout=out, stderr=subprocess.STDOUT)
    if result.returncode:
        raise ValueError(f"External tool exited with {result.returncode}. See {log}")
    marker.unlink()


def print_resume(root, case, variant, stage):
    launcher = "test/openroad/ORD_3D_NEW_FLOW.sh"
    command = f"START_FROM={stage.resume} bash {launcher} {case.parent} {variant} openroad {case.name}"
    # The launcher sets WORK_HOME=. after changing to its own repository root.
    if (root / launcher).is_file() and (root / "designs" / case / "config.mk").is_file():
        print(f"(cd {shlex.quote(str(root))} && {command})")
    else:
        print(f"To resume, put results/{case}/{variant} in a matching TaiWei checkout "
              "and run the following from that checkout's root.")
        print(command)


def exchange(args):
    root = args.repo_root.resolve()
    bundle = args.bundle.absolute()
    src, dst = bundle / "input", bundle / "output"
    manifest = bundle / "manifest.json"
    exporting = args.action in ("export", "run")
    publishing = args.action in ("import", "run")
    if exporting:
        meta = dict(schema=1, platform=args.platform, design=args.design, source=args.source, stage=args.stage)
    else:
        if bundle.is_symlink() or manifest.is_symlink() or os.path.lexists(bundle / "run.incomplete"):
            raise ValueError("Invalid exchange bundle or incomplete external run")
        meta = json.loads(manifest.read_text(encoding="utf-8"))
        if not isinstance(meta, dict) or meta.get("schema") != 1:
            raise ValueError("Unsupported exchange manifest")
    stage = STAGES.get(flow_name(meta.get("stage")))
    if stage is None:
        raise ValueError("Unknown exchange stage")
    case = Path(flow_name(meta.get("platform"))) / flow_name(meta.get("design"))
    prior = root / "results" / case / flow_name(meta.get("source"))
    if publishing:
        target = fresh_destination(root, case, args.variant, bundle.resolve())
    if exporting:
        if prior.resolve() in bundle.resolve().parents:
            raise ValueError("Keep the bundle outside the source variant")
        original = checkpoint(prior, stage.input_stem)
        if os.path.lexists(bundle):
            raise ValueError(f"Exchange directory already exists: {bundle}. Use a fresh bundle or variant.")
        bundle.mkdir(parents=True)
        copy_files(prior, src, original)
        dst.mkdir()
        if checkpoint(src, stage.input_stem, exact=True) != original:
            raise ValueError("Source changed during export")
        check_input(src, stage.input_stem)
        meta.update(input_sha256=original, **stage._asdict())
        write_json(manifest, meta)
        required = ".def" if args.stage in OPTIONAL_VERILOG else ".{def,v}"
        print(f"[{args.stage}] {prior / stage.input_stem}.{{def,v,sdc}} -> {stage.output_stem} -> {stage.resume}")
        print(f"Tool input: {src / stage.input_stem}.{{def,v,sdc}}")
        if args.stage == "route":
            required += f" (also write {stage.output_stem}.v if the netlist changes)"
        print(f"Required output: {dst / stage.output_stem}{required}", flush=True)
        if args.action == "export":
            return
        invoke(bundle, stage, args.command)
    if any(meta.get(key) != value for key, value in stage._asdict().items()):
        raise ValueError("Stage and checkpoint names disagree")
    if checkpoint(src, stage.input_stem, exact=True) != meta.get("input_sha256"):
        raise ValueError("Bundle input changed after export")
    # Native validation reads the original SDC as Tcl. Verify its provenance
    # even when no publication is requested.
    if (publishing or args.physical) and checkpoint(prior, stage.input_stem) != meta["input_sha256"]:
        raise ValueError("Source variant changed after export")

    def validate(output, output_hashes):
        checks = check_handoff(src, stage.input_stem, output, stage.output_stem, stage=meta["stage"],
                               platform=meta["platform"], design=meta["design"], physical=args.physical)
        if args.equivalence_script:
            script = args.equivalence_script.resolve(strict=True)
            if not script.is_file():
                raise ValueError(f"Expected an executable file: {script}")
            digest = sha256(script)
            result = subprocess.run([script, src, stage.input_stem, output, stage.output_stem],
                                    env=dict(os.environ, TAIWEI_PLATFORM=meta["platform"],
                                             TAIWEI_DESIGN=meta["design"]), stdout=sys.stderr)
            if result.returncode:
                raise ValueError(f"Equivalence script exited with {result.returncode}: {script}")
            checks["equivalence"] = {"status": "passed", "script": str(script), "sha256": digest}
        if args.equivalence_script or args.physical:
            if (checkpoint(src, stage.input_stem, exact=True) != meta["input_sha256"]
                    or checkpoint(output, stage.output_stem, exact=True) != output_hashes):
                raise ValueError("Checker changed the input or output checkpoint")
        return checks

    # Validate the same three files for offline checks and publication. Stage
    # imports on the destination filesystem so the final rename is atomic.
    parent = target.parent if publishing else None
    with tempfile.TemporaryDirectory(dir=parent, prefix=".exchange-") as tmp:
        payload = Path(tmp) / "checkpoint"
        output_hashes, inherited = prepare_output(src, dst, payload, meta)
        checks = validate(payload, output_hashes)
        checks["inherited_files"] = inherited
        if not publishing:
            print(json.dumps(checks, indent=2, sort_keys=True))
            return

        fresh_destination(root, case, args.variant, bundle.resolve())
        receipt = bundle / f"{args.variant}.receipt.json"
        write_json(receipt, dict(meta, variant=args.variant, output_sha256=output_hashes, checks=checks))
        try:
            payload.rename(target)
        except OSError:
            receipt.unlink()
            raise
    if inherited:
        print(f"Reused from input: {', '.join(inherited)}")
    print(f"Checks: structural passed, physical {checks['physical']['status']}, "
          f"equivalence {checks['equivalence']['status']}")
    print(f"Published {target / stage.output_stem}.{{def,v,sdc}}. See {receipt}")
    if not args.physical or not args.equivalence_script:
        omitted = [name for name, enabled in (("physical checks", args.physical),
                                               ("equivalence", args.equivalence_script)) if not enabled]
        print(f"Validation skipped: {', '.join(omitted)}", file=sys.stderr)
    print_resume(root, case, args.variant, stage)


if __name__ == "__main__":
    try:
        exchange(parse_args())
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"ERROR: {exc}")
