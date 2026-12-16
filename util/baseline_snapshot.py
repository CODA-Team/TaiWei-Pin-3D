#!/usr/bin/env python3
"""Freeze or verify the inputs of a native OpenROAD experiment without running the design."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

SCHEMA = "taiwei.baseline-inputs.v1"
ROOT = Path(__file__).resolve().parents[1]


def sha256(path: Path) -> str:
    if not path.is_file():
        raise ValueError(f"missing file: {path}")
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def run(root: Path, *command: str) -> str:
    return subprocess.check_output(command, cwd=root, text=True).rstrip("\n")


def revision(root: Path) -> dict:
    if not (root / ".git").exists():
        raise ValueError(f"expected a Git checkout: {root}")
    # Changes in a checked-out tool are captured in that tool's own repository.
    status = run(root, "git", "status", "--porcelain=v1", "-z", "--no-renames",
                 "--untracked-files=all", "--ignore-submodules=dirty")
    changes = {}
    for item in status.split("\0"):
        if not item:
            continue
        name = item[3:]
        path = root / name
        entry = {"status": item[:2]}
        if path.is_symlink():
            entry["symlink_sha256"] = hashlib.sha256(os.readlink(path).encode()).hexdigest()
        elif path.is_dir():
            entry["commit"] = run(path, "git", "rev-parse", "HEAD")
        elif path.exists():
            entry.update(sha256=sha256(path), mode=oct(path.stat().st_mode & 0o777))
        changes[name] = entry
    return {"commit": run(root, "git", "rev-parse", "HEAD"), "changes": changes}


def tool(root: Path, variable: str, default: Path, flag: str) -> dict:
    name = os.environ.get(variable) or str(default)
    path = root / (shutil.which(name) or name) if "/" not in name else root / name
    version = run(root, str(path), flag).strip()
    if not version:
        raise ValueError(f"empty version from {path}")
    return {"version": version, "sha256": sha256(path)}


def capture(root: Path, selection: dict) -> dict:
    tech, case, variant = (selection[key] for key in ("tech", "case", "variant"))
    for name in (tech, case, variant):
        if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.+-]*", name):
            raise ValueError(f"invalid experiment identifier: {name!r}")
    orfs = (root / (os.environ.get("ORFS_DIR") or "../ORFS-Research")).resolve()
    sources = {"flow": revision(root)}
    repos = {"TaiWei": root.parent, "ORFS": orfs}
    for name in ("OpenROAD", "yosys", "yosys-research"):
        repos[name] = orfs / "tools" / name
    for name, repo in repos.items():
        if (repo / ".git").exists():
            sources[name] = revision(repo)

    design = Path("designs") / tech / case
    files = [design / "config.mk", design / "config2d.mk"]
    for path in (Path("settings.mk"), design / "constraint.sdc", design / "fastroute.tcl",
                 Path("platforms") / tech / "config.mk"):
        if (root / path).is_file():
            files.append(path)
    files.extend(Path(value) for value in selection["inputs"])
    inputs = {str(path): sha256(root / path) for path in files}

    config = run(root, "bash", "test/common/run_stage.sh", tech, variant, "openroad", case,
                 "ord-show-config")
    if not config.strip():
        raise ValueError("empty ord-show-config output")
    config = config.replace(str(root), "$FLOW_HOME").replace(str(orfs), "$ORFS_DIR")
    install = orfs / "tools" / "install"
    tools = {
        "OpenROAD": tool(root, "OPENROAD_EXE", install / "OpenROAD/bin/openroad", "-version"),
        "Yosys": tool(root, "YOSYS_EXE", install / "yosys/bin/yosys", "-V"),
    }
    return {"selection": selection, "sources": sources, "files_sha256": inputs,
            "tools": tools, "config": config.splitlines()}


def fingerprint(data: dict) -> str:
    return hashlib.sha256(json.dumps(data, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    create = sub.add_parser("create", help="Write a new manifest outside the checkout.")
    verify = sub.add_parser("verify", help="Check the manifest and the current experiment inputs.")
    for command in (create, verify):
        command.add_argument("manifest", type=Path)
        command.add_argument("--repo-root", type=Path, default=ROOT)
    for field in ("tech", "case", "variant"):
        create.add_argument("--" + field, required=True)
    create.add_argument("--allow-dirty", action="store_true", help="Record local changes explicitly.")
    create.add_argument("--input", action="append", default=[], metavar="FILE",
                        help="Also hash this file (relative to repo root or absolute). Repeatable.")
    args = parser.parse_args()
    root, path = args.repo_root.resolve(), args.manifest.resolve()
    try:
        if args.action == "create":
            top = root.parent if (root.parent / ".git").exists() else root
            if top in path.parents:
                raise ValueError("write the manifest outside the source checkouts")
            files = []
            for name in args.input:
                item = Path(name)
                if item.is_absolute():
                    item = item.resolve()
                    if item.is_relative_to(root):
                        item = item.relative_to(root)
                files.append(str(item))
            spec = {"tech": args.tech, "case": args.case, "variant": args.variant, "inputs": files}
            data = capture(root, spec)
            dirty = [name for name, repo in data["sources"].items() if repo["changes"]]
            if dirty and not args.allow_dirty:
                raise ValueError(f"dirty source trees {dirty}. Review changes or use --allow-dirty")
            document = {"schema": SCHEMA, "created_at": datetime.now(timezone.utc).isoformat(),
                        "sha256": fingerprint(data), "data": data}
            with path.open("x", encoding="utf-8") as out:
                json.dump(document, out, indent=2, sort_keys=True)
                out.write("\n")
        else:
            document = json.loads(path.read_text(encoding="utf-8"))
            data = document["data"]
            if document["schema"] != SCHEMA or document["sha256"] != fingerprint(data):
                raise ValueError("manifest schema or SHA-256 mismatch")
            current = capture(root, data["selection"])
            if current != data:
                changed = [k for k in current.keys() | data.keys() if current.get(k) != data.get(k)]
                raise ValueError(f"experiment inputs changed: {', '.join(sorted(changed))}")
        print(f"[snapshot] {args.action} OK  {document['sha256']}  {path}")
        return 0
    except (OSError, ValueError, TypeError, KeyError, subprocess.CalledProcessError) as exc:
        print(f"[snapshot] {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
