#!/usr/bin/env python3
"""Check a TaiWei portable checkpoint without loading a foreign native database."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

if __package__:
    from .handoff_stages import EDIT_MODES, FLOORPLAN, INSERTABLE, MACRO, PLACEMENT, STAGES
    from .flat_netlist import read_verilog
else:
    from handoff_stages import EDIT_MODES, FLOORPLAN, INSERTABLE, MACRO, PLACEMENT, STAGES
    from flat_netlist import read_verilog


ROOT = Path(__file__).resolve().parents[1]
_LOCATION = re.compile(r"\+\s+(PLACED|FIXED|COVER)\s+\(\s*(-?\d+)\s+(-?\d+)\s*\)\s+(\w+)")
_ENDPOINT = re.compile(r"\s*\(\s*(\S+)\s+(\S+?)\s*\)")
# A non-default clock rule can insert TAPER or TAPERRULE before the first point.
_ROUTE_START = re.compile(r"\+\s+(?:ROUTED|FIXED|COVER)\s+\S+\s+(?:(?:TAPER|TAPERRULE\s+\S+)\s+)?\(")
_TIER = re.compile(r"_(upper|bottom|lower)$", re.I)


@dataclass
class Design:
    top: str
    units: int
    die: tuple
    ports: dict
    io_locations: dict
    masters: dict
    pins: dict
    fixed: dict
    supplies: set
    grids: set
    unplaced: int
    unrouted: list

    def summary(self):
        return dict(top=self.top, dbu_per_micron=self.units, ports=len(self.ports),
                    instances=len(self.masters), fixed=len(self.fixed),
                    signal_connections=len(self.pins), unplaced=self.unplaced,
                    unrouted_multi_pin_nets=len(self.unrouted))


def _same(label, expected, actual):
    if expected == actual:
        return
    for key, value in expected.items():
        if actual.get(key) != value:
            raise ValueError(f"{label} mismatch at {key}: expected {value}, got {actual.get(key)}")
    raise ValueError(f"{label} has unexpected entry {next(k for k in actual if k not in expected)}")


def _one(text, expr, name):
    found = re.findall(expr, text, re.M)
    if len(found) != 1:
        raise ValueError(f"Expected exactly one {name}")
    return found[0]


def _records(text, name):
    section = _one(text, rf"^[ \t]*{name}\s+(\d+)\s*;([\s\S]*?)^[ \t]*END\s+{name}\b", name)
    seen = set()
    for record in section[1].split(";"):
        if not record.strip():
            continue
        fields = record.strip().split(None, 2)
        if len(fields) < 2 or fields[0] != "-" or fields[1] in seen:
            raise ValueError(f"Malformed or duplicate DEF {name} entry: {record[:90]}")
        seen.add(fields[1])
        yield fields[1], fields[2] if len(fields) == 3 else ""
    if len(seen) != int(section[0]) or not seen or not section[1].rstrip().endswith(";"):
        raise ValueError(f"Missing or incorrect DEF {name} records")


def _read_def(text):
    text = re.sub(r"(?m)^[ \t]*#.*", "", text)
    text = re.sub(r"\\(.)", r"\1", text)
    if not text.rstrip().endswith("END DESIGN"):
        raise ValueError("Incomplete DEF, missing END DESIGN")
    top = _one(text, r"^[ \t]*DESIGN\s+(\S+)\s*;", "DESIGN")
    units = int(_one(text, r"^[ \t]*UNITS\s+DISTANCE\s+MICRONS\s+(\d+)\s*;", "UNITS"))
    area = _one(text, r"^[ \t]*DIEAREA\s+([^;]+);", "DIEAREA")
    die = tuple(map(int, re.findall(r"-?\d+", area)))
    if units <= 0 or len(die) != 4 or die[0] >= die[2] or die[1] >= die[3]:
        raise ValueError("Expected positive DBU and rectangular DEF DIEAREA")
    masters, fixed, ports, pins, supplies, unrouted = {}, {}, {}, {}, set(), []
    unplaced = 0
    for inst, data in _records(text, "COMPONENTS"):
        master = data.split(None, 1)[0] if data else ""
        if not _TIER.search(master):
            raise ValueError(f"Unknown tier for {inst} ({master})")
        masters[inst] = master
        loc = _LOCATION.search(data)
        if not loc:
            unplaced += 1
        elif loc[1] in {"FIXED", "COVER"}:
            fixed[inst] = (master, *loc.groups())

    grids = set()
    if re.search(r"(?m)^[ \t]*SPECIALNETS\s+", text):
        for name, data in _records(text, "SPECIALNETS"):
            kind = re.search(r"\+\s+USE\s+(POWER|GROUND)\b", data)
            if kind and re.search(r"\+\s+(ROUTED|FIXED|COVER)\s+", data):
                grids.add((name, kind[1]))
    port_nets, io_locations = {}, {}
    for pin, data in _records(text, "PINS"):
        location = _LOCATION.search(data)
        if location:
            layers = tuple(re.findall(r"\+\s+LAYER\s+(\S+)", data))
            io_locations[pin] = (layers, *location.groups()[1:])
        ports[pin] = _one(data, r"\+\s+DIRECTION\s+(INPUT|OUTPUT|INOUT)\b", f"direction for {pin}")
        port_nets["PIN", pin] = _one(data, r"\+\s+NET\s+(\S+)", f"net for {pin}")
    for name, data in _records(text, "NETS"):
        # Physical supply pins do not occur in TaiWei signal-only Verilog.
        power = re.search(r"\+\s+USE\s+(POWER|GROUND)\b", data)
        if power:
            supplies.add((name, power[1]))
            continue
        terms = re.split(r"(?:^|\s)\+\s", data, maxsplit=1)[0].strip()
        start = count = 0
        while start < len(terms):
            match = _ENDPOINT.match(terms, start)
            if not match:
                raise ValueError(f"Unsupported DEF connection in net {name}: {terms[start:start+70]}")
            key = match.groups()
            if key in pins:
                raise ValueError(f"Multiple connections to {key}")
            pins[key] = name
            count += 1
            start = match.end()
        if count > 1 and not _ROUTE_START.search(data):
            unrouted.append(name)
    _same("DEF PINS/NETS", port_nets, {k: v for k, v in pins.items() if k[0] == "PIN"})
    return Design(top, units, die, ports, io_locations, masters, pins, fixed, supplies, grids, unplaced, unrouted)


def _read(directory, stem):
    if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*", stem):
        raise ValueError(f"Invalid checkpoint stem {stem!r}")
    if (directory / f"{stem}.incomplete").exists():
        raise ValueError(f"Incomplete checkpoint {stem}")
    for ext in ("def", "v", "sdc"):
        path = directory / f"{stem}.{ext}"
        if path.is_symlink() or not path.is_file() or not path.stat().st_size:
            raise ValueError(f"Missing, empty or symlinked file: {path}")
    design = _read_def((directory / f"{stem}.def").read_text())
    top, ports, masters, pins = read_verilog((directory / f"{stem}.v").read_text())
    if top != design.top:
        raise ValueError(f"DEF/Verilog design mismatch: {design.top} vs {top}")
    _same("DEF/Verilog ports", design.ports, ports)
    _same("DEF/Verilog instances", design.masters, masters)
    _same("DEF/Verilog connectivity", design.pins, pins)
    sdc = (directory / f"{stem}.sdc").read_text()
    if not any(line.strip() and not line.lstrip().startswith("#") for line in sdc.splitlines()):
        raise ValueError("Missing constraints in SDC")
    for name in re.findall(r"(?m)^\s*current_design\s+([^\s;]+)", sdc):
        if name.strip('{}"') != top:
            raise ValueError(f"SDC current_design {name} disagrees with {top}")
    return design


def check_input(input_dir: Path, input_stem: str) -> dict:
    return _read(Path(input_dir), input_stem).summary()


def _physical(output_def, trusted_sdc, platform, design, stage, *, lock_source=None):
    for part in (platform, design):
        if not part or not re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_.+-]*", part):
            raise ValueError("Physical checks require a platform and design nickname")
    config = ROOT / "designs" / platform / design / "config.mk"
    if not config.is_file():
        raise ValueError(f"Missing design config {config}")
    # The checker reads only the original SDC. No native DB, candidate Tcl
    # files or make fragments are used. Keep reports outside every variant.
    with tempfile.TemporaryDirectory(prefix="taiwei-check-") as work:
        env = dict(os.environ, SDC_IN=str(trusted_sdc.resolve()))
        for key in ("RESULTS_DIR", "OBJECTS_DIR", "LOG_DIR", "REPORTS_DIR",
                    "MAKEFLAGS", "MAKEOVERRIDES", "MFLAGS", "GNUMAKEFLAGS"):
            env.pop(key, None)

        def inspect(path, lock_mode):
            env.update(DEF_IN=str(path.resolve()), HANDOFF_LOCK_MODE=lock_mode)
            result = subprocess.run(["make", "-s", "ord-check-handoff", f"DESIGN_CONFIG={config}",
                                     f"WORK_HOME={work}", "NUM_CORES=1", f"HANDOFF_STAGE={stage}"],
                                    cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT)
            if result.returncode or "HANDOFF_CHECK_COMPLETE" not in result.stdout.splitlines():
                raise ValueError(f"OpenROAD handoff check failed:\n{result.stdout[-2400:]}")
            return result.stdout

        output = inspect(output_def, "candidate" if lock_source else "off")
        if lock_source:
            source = inspect(lock_source, "source")

            def locks(text):
                return sorted(line for line in text.splitlines() if line.startswith("HANDOFF_LOCK "))

            if locks(source) != locks(output):
                raise ValueError("Insertion changed locked instances or nets (set_dont_touch)")
        checks = {"status": "passed", "placement": stage not in FLOORPLAN and stage != "global-place", "route": stage == "route"}
        if stage == "route":
            crossing, cuts = _one(output, r"^HANDOFF_BONDS (\d+) (\d+)$", "HB check result")
            checks.update(cross_tier_signals=int(crossing), bond_cuts=int(cuts))
        return checks


def check_handoff(input_dir: Path, input_stem: str, output_dir: Path, output_stem: str, *,
                  stage: str, platform: str | None = None, design: str | None = None,
                  physical: bool = False, edit_mode: str | None = None) -> dict:
    """Validate a pair of triples. Raise ValueError before a failed pair is published."""
    if stage not in STAGES:
        raise ValueError(f"Unsupported handoff stage: {stage}")
    if edit_mode is not None and (stage not in INSERTABLE or edit_mode not in EDIT_MODES):
        raise ValueError(f"Unsupported insertion: {stage} ({edit_mode})")
    input_dir, output_dir = Path(input_dir), Path(output_dir)
    before = _read(input_dir, input_stem)
    after = _read(output_dir, output_stem)
    if (before.top, before.units, before.die) != (after.top, after.units, after.die):
        raise ValueError("Changed design, DBU or DIEAREA")
    _same("Top-level ports", before.ports, after.ports)
    if stage == "io-place":
        if after.io_locations.keys() != after.ports.keys() or any(not loc[0] for loc in after.io_locations.values()):
            raise ValueError("All IO ports must be assigned a layer and location")
    else:
        _same("IO locations", before.io_locations, after.io_locations)
    # Macro placers may fix newly placed blocks, never move a previously fixed one.
    locked = {k: v for k, v in after.fixed.items() if k in before.fixed} if stage in MACRO else after.fixed
    _same("Fixed components", before.fixed, locked)
    if stage == "pdn":
        required = {(tier + "_" + pin, kind) for tier in ("TOP", "BOT")
                    for pin, kind in (("VDD", "POWER"), ("VSS", "GROUND"))}
        if not required.issubset(after.grids) or not required.issubset(after.supplies):
            raise ValueError("Missing routed or connected TOP/BOT power/ground nets")
    elif before.supplies != after.supplies:
        raise ValueError("Changed power/ground nets")
    if not before.grids.issubset(after.grids):
        raise ValueError(f"Missing routed supply SPECIALNETS: {sorted(before.grids - after.grids)}")
    if after.unplaced and stage not in FLOORPLAN:
        raise ValueError(f"Output has {after.unplaced} unplaced components")
    if stage == "route" and after.unrouted:
        raise ValueError(f"Missing routing for {len(after.unrouted)} nets, e.g. {after.unrouted[0]}")
    if edit_mode == "geometry" or (edit_mode is None and stage in PLACEMENT | FLOORPLAN):
        _same("Placement masters", before.masters, after.masters)
        _same("Placement connectivity", before.pins, after.pins)
    sdc = input_dir / f"{input_stem}.sdc"
    if sdc.read_bytes() != (output_dir / f"{output_stem}.sdc").read_bytes():
        raise ValueError("SDC changed. Omit the output SDC during exchange or copy the original byte-for-byte.")
    status = {"status": "not_run"}
    if physical:
        status = _physical(output_dir / f"{output_stem}.def", sdc, platform, design, stage,
                           lock_source=input_dir / f"{input_stem}.def" if edit_mode else None)
    return {"input": before.summary(), "output": after.summary(),
            "connectivity_unchanged": before.pins == after.pins,
            "masters_unchanged": before.masters == after.masters,
            "physical": status, "equivalence": {"status": "not_run"}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input_dir", type=Path)
    parser.add_argument("input_stem")
    parser.add_argument("output_dir", type=Path)
    parser.add_argument("output_stem")
    parser.add_argument("--stage", choices=sorted(STAGES), required=True)
    parser.add_argument("--platform")
    parser.add_argument("--design")
    parser.add_argument("--physical", action="store_true")
    try:
        print(json.dumps(check_handoff(**vars(parser.parse_args())), indent=2))
    except (OSError, ValueError) as error:
        parser.exit(1, f"Invalid checkpoint: {error}\n")


if __name__ == "__main__":
    main()
