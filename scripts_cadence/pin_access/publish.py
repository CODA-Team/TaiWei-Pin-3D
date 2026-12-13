"""Publish audited route files and keep any previous handoff recoverable."""

import argparse
import os
from pathlib import Path
import shutil
import tempfile


def publish(source, results, objects, design):
    enc = f"{design}_postRoute.enc"
    files = ("5_route.def", "5_route.v", "5_route.sdc")
    for path in (*files, enc):
        if not (source / path).is_file() or not (source / path).stat().st_size:
            raise ValueError(f"Missing or empty Innovus output: {source / path}")
    if not (source / f"{enc}.dat").is_dir():
        raise ValueError(f"Missing ENC database: {source / enc}.dat")

    with tempfile.TemporaryDirectory(prefix=".cell_flip_stage.", dir=results) as directory:
        staged = Path(directory)
        for filename in files:
            shutil.copy2(source / filename, staged / filename)
        moves = [(staged / filename, results / filename) for filename in files]
        manifest = Path("handoffs/route-legacy.tcl")
        if (source / manifest).is_file():
            (results / manifest.parent).mkdir(exist_ok=True)
            moves.append((source / manifest, results / manifest))
        moves.extend(((source / f"{enc}.dat", objects / f"{enc}.dat"),
                      (source / enc, objects / enc)))

        backups = {}
        moved = []
        try:
            for new, dest in moves:
                if os.path.lexists(dest):
                    if dest.parent not in backups:
                        backups[dest.parent] = Path(tempfile.mkdtemp(prefix=".cell_flip_previous.", dir=dest.parent))
                    os.replace(dest, backups[dest.parent] / dest.name)
                os.replace(new, dest)
                moved.append((new, dest))
        except OSError:
            for new, dest in reversed(moved):
                os.replace(dest, new)
            for directory in backups.values():
                for old in directory.iterdir():
                    os.replace(old, directory.parent / old.name)
                directory.rmdir()
            raise

    print(f"Published 5_route.def/.v/.sdc in {results} and {enc}.dat in {objects}")
    for directory in backups.values():
        print(f"Previous handoff preserved in {directory}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("results", type=Path)
    parser.add_argument("objects", type=Path)
    parser.add_argument("design")
    args = parser.parse_args()
    try:
        publish(args.source, args.results, args.objects, args.design)
    except (OSError, ValueError) as exc:
        parser.exit(1, f"Cell-Flip publication: {exc}\n")
