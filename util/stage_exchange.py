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
    from .handoff_stages import STAGES
    from .check_handoff import check_handoff, check_input
else:
    from handoff_stages import STAGES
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


def checkpoint(directory, stem, *, exact=False):
    names = [f"{stem}.{ext}" for ext in EXTENSIONS]
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError(f"Expected a checkpoint directory: {directory}")
    if os.path.lexists(directory / f"{stem}.incomplete"):
        raise ValueError(f"Incomplete checkpoint: {directory / stem}")
    if exact and set(p.name for p in directory.iterdir()) != set(names):
        raise ValueError(f"{directory} must contain exactly {', '.join(names)}")
    hashes = {}
    for name in names:
        path = directory / name
        if path.is_symlink() or not path.is_file() or not path.stat().st_size:
            raise ValueError(f"Expected a nonempty regular file: {path}")
        hashes[name] = sha256(path)
    return hashes


def copy_files(src, dst, names):
    dst.mkdir()
    for name in names:
        shutil.copyfile(src / name, dst / name)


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
    # A failed tool may still have produced all three outputs. Keep the marker
    # until successful exit so a subsequent import cannot publish those files.
    marker = bundle / "run.incomplete"
    marker.touch(exist_ok=False)
    src, dst = str(bundle / "input"), str(bundle / "output")
    argv = [arg.replace("{input}", src).replace("{output}", dst) for arg in command]
    env = dict(os.environ, TAIWEI_INPUT_DIR=src, TAIWEI_OUTPUT_DIR=dst,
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
        bundle.mkdir(parents=True)
        copy_files(prior, src, original)
        dst.mkdir()
        if checkpoint(src, stage.input_stem, exact=True) != original:
            raise ValueError("Source changed during export")
        check_input(src, stage.input_stem)
        meta.update(input_sha256=original, **stage._asdict())
        write_json(manifest, meta)
        print(f"Exported {src / stage.input_stem}.{{def,v,sdc}}. Write {dst / stage.output_stem}.{{def,v,sdc}}.")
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
    output_hashes = checkpoint(dst, stage.output_stem, exact=True)
    if output_hashes[stage.output_stem + ".sdc"] != meta["input_sha256"][stage.input_stem + ".sdc"]:
        raise ValueError("External tools must preserve the input SDC byte for byte")

    def validate(output):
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

    if not publishing:
        print(json.dumps(validate(dst), indent=2, sort_keys=True))
        return

    # Check the exact copy that will be published. Keep native state, manifests,
    # logs and failed runs out of the destination variant.
    with tempfile.TemporaryDirectory(dir=target.parent, prefix=".exchange-") as tmp:
        payload = Path(tmp) / "checkpoint"
        copy_files(dst, payload, output_hashes)
        if checkpoint(payload, stage.output_stem) != output_hashes:
            raise ValueError("Output changed during import")
        checks = validate(payload)
        fresh_destination(root, case, args.variant, bundle.resolve())
        receipt = bundle / f"{args.variant}.receipt.json"
        write_json(receipt, dict(meta, variant=args.variant, output_sha256=output_hashes, checks=checks))
        try:
            payload.rename(target)
        except OSError:
            receipt.unlink()
            raise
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
