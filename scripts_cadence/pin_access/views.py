"""Reverse the routing stack for upper pin access without exchanging CTS masters."""

import argparse
import json
import re
import shutil
from pathlib import Path

from stack import LAYER, require, reverse_lef, reverse_via


def name(raw):
    """Normalize DEF's backslash escapes."""
    return re.sub(r"\\(.)", r"\1", raw)


def units(text):
    match = re.search(r"(?m)^\s*UNITS DISTANCE MICRONS ([1-9]\d*)\s*;", text)
    require(match, "Missing DEF distance units")
    return int(match[1])


def section(text, label, optional=False):
    match = re.search(
        rf"^[ \t]*{label}[ \t]+(\d+)[ \t]*;([^\S\n]*\n.*?)^[ \t]*END {label}[ \t]*$",
        text, re.M | re.S,
    )
    require(match or optional, f"Missing DEF {label} section")
    return match


def records(match):
    entries = list(re.finditer(r"^[ \t]*-\s+(\S+)(.*?)(?<!\\);", match[2], re.S | re.M))
    require(len(entries) == int(match[1]), f"DEF record count disagrees with header: {match[0][:80]}")
    return entries


def edit_records(text, label, transform):
    match = section(text, label)
    body = match[2]
    parts = []
    offset = 0
    for entry in records(match):
        parts.extend((body[offset:entry.start()], transform(entry)))
        offset = entry.end()
    return text[:match.start(2)] + "".join(parts) + body[offset:] + text[match.end(2):]


PLACEMENT = re.compile(r"\+\s+(PLACED|FIXED|COVER)\s+\(\s*(-?\d+)\s+(-?\d+)\s+\)\s+(\w+)")
ORIENTATIONS = {"N", "S", "W", "E", "FN", "FS", "FW", "FE"}


def placements(text):
    components = {}
    for rec in records(section(text, "COMPONENTS")):
        inst = name(rec[1])
        master = rec[2].split()[0]
        loc = PLACEMENT.search(rec[2])
        require(loc and loc[4] in ORIENTATIONS, f"Unplaced or unsupported orientation: {inst}")
        require(inst not in components, f"Duplicate DEF instance: {inst}")
        components[inst] = (master, int(loc[2]), int(loc[3]), loc[4])
    return components


def net_connections(text):
    nets = {}
    for rec in records(section(text, "NETS")):
        net = name(rec[1])
        require(net not in nets, f"Duplicate DEF net: {net}")
        header = re.split(r"\s+\+\s+", rec[2], maxsplit=1)[0]
        endpoints = re.findall(r"\(\s*(\S+)\s+([^()\s]+)\s*\)", header)
        require(header.count("(") == len(endpoints), f"Unsupported endpoint syntax on NETS net {net}")
        nets[net] = frozenset((name(i), name(p)) for i, p in endpoints)
    return nets


def read_profile(path):
    profile = json.loads(path.read_text())
    suffixes = [profile[k] for k in ("upper_suffix", "lower_suffix")]
    require(all(isinstance(x, str) and x for x in suffixes) and
            not any(a.endswith(b) for a, b in (suffixes, suffixes[::-1])),
            "Cell tier suffixes must be distinct and non-overlapping")
    fields = {"upper_suffix", "lower_suffix", "pin_layers", "additional_pin_layers", "cuts",
              "precheck_layers", "height_reference", "route_tech", "harvest_qrc",
              "harvest_swap_vias", "harvest_auto_via", "harvest_eco"}
    require(profile.keys() <= fields, f"Unknown pin access fields: {sorted(profile.keys() - fields)}")
    for key in ("pin_layers", "precheck_layers", "additional_pin_layers"):
        names = profile.get(key, [])
        require(isinstance(names, list) and (names or key == "additional_pin_layers") and
                all(isinstance(layer, str) and layer for layer in names), f"Invalid {key}")
    require(isinstance(profile["cuts"], dict) and profile["cuts"], "Missing access cuts")
    for key in ("harvest_swap_vias", "harvest_auto_via", "harvest_eco"):
        require(isinstance(profile.get(key, False), bool), f"Expected boolean {key}")
    return profile


def check_layers(text, profile):
    stack = list(LAYER.finditer(text))
    metals = {m[1] for m in stack if m[2] == "ROUTING"}
    pins = set(profile["pin_layers"]) | set(profile.get("additional_pin_layers", []))
    require(pins <= metals, f"Unknown pin layers: {sorted(pins - metals)}")
    require(set(profile["precheck_layers"]) <= {m[1] for m in stack}, "Unknown precheck layer")
    cuts = {m[1]: {stack[i-1][1], stack[i+1][1]} for i, m in enumerate(stack)
            if 0 < i < len(stack)-1 and m[2] == "CUT"}
    for cut, spec in profile["cuts"].items():
        require(cut in cuts and spec["def_layer"] in cuts[cut], f"Invalid DEF anchor layer for {cut}")
        if "pin_layer" in spec:
            require(spec["pin_layer"] in pins & cuts[cut], f"Invalid pin contact layer for {cut}")


def reverse_def(text):
    if not section(text, "VIAS", optional=True):
        return text

    def via(rec):
        return rec[0][:rec.start(2) - rec.start()] + reverse_via(rec[2]) + ";"

    return edit_records(text, "VIAS", via)


def clock_routing_input(source):
    """Detach pre-routed CTS wires from the private two-pass routing copy."""
    count = 0

    def unroute_clock(rec):
        nonlocal count
        text = rec[0]
        if not re.search(r"\+\s+USE\s+CLOCK\b", text):
            return text
        # Keep the endpoints, NDR, USE, WEIGHT and other net properties.
        # Reject complex routes instead of stripping unrelated constraints.
        route = r"\+\s+(?:ROUTED|FIXED)\s+.*?(?=\s+\+\s+|;)"
        clean, n = re.subn(route, "", text, flags=re.S)
        if n:
            require(not re.search(r"\+\s+(?:SHIELD|SHAPE|MASK|COVER)\b", clean),
                    f"Unsupported clock routing syntax on {rec[1]}")
            count += 1
        return clean

    result = edit_records(source, "NETS", unroute_clock)
    require(net_connections(source) == net_connections(result), "Clock routing changed net endpoints")
    return result, count


def prepare(seed, work, profile_path, reroute_clocks=False, tech_lef=None):
    profile = read_profile(profile_path)
    if "route_tech" in profile:
        tech_lef = profile_path.parent / profile["route_tech"]
    require(tech_lef and tech_lef.is_file(), "Missing route technology LEF")
    tech = tech_lef.read_text()
    reversed_tech = reverse_lef(tech, profile.get("height_reference", "stack"))
    check_layers(tech, profile)
    harvest = work / "harvest.tech.lef"
    harvest.write_text(reversed_tech)
    for stage, path in (("harvest", harvest), ("route", tech_lef)):
        (work / f"{stage}.lef.path").write_text(f"{path.resolve(strict=True)}\n")
    (work / "profile.json").write_text(profile_path.read_text())
    for key in ("upper_suffix", "lower_suffix"):
        (work / f"{key}.txt").write_text(profile[key])
    # Only booleans cross the Python/Tcl boundary here. No generated Tcl code.
    auto = int(profile["harvest_auto_via"]) if "harvest_auto_via" in profile else "inherit"
    swap = int(profile.get("harvest_swap_vias", False))
    eco = int(profile.get("harvest_eco", False))
    (work / "harvest.options").write_text(f"{auto} {swap} {eco}\n")
    if "harvest_qrc" in profile:
        qrc = (profile_path.parent / profile["harvest_qrc"]).resolve(strict=True)
        require(qrc.is_file(), "Invalid harvest QRC file")
        (work / "harvest.qrc.path").write_text(f"{qrc}\n")

    source = (seed / "4_cts.def").read_text()
    if reroute_clocks:
        # run.sh copies 4_cts.* under PA_WORK. Never rewrite the published CTS.
        source, count = clock_routing_input(source)
        print(f"Layer flip: rerouting {count} CTS clock nets in both passes")
        if count:
            (work / "routing_input.def").write_text(source)
    original = placements(source)
    require(any(p[0].endswith(profile["upper_suffix"]) for p in original.values()),
            "CTS has no upper-tier cells")
    flipped = reverse_def(source)
    for label in ("COMPONENTS", "SPECIALNETS", "NETS", "PINS"):
        before = section(source, label, optional=label == "PINS")
        if before:
            require(section(flipped, label)[0] == before[0], f"Layer flip changed {label}")
    dest = work / "flip"
    dest.mkdir()
    (dest / "4_cts.def").write_text(flipped)
    for filename in ("4_cts.v", "4_cts.sdc"):
        shutil.copyfile(seed / filename, dest / filename)
    print(f"Layer flip: {len(original)} placements retained, no cell or supply substitutions", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("seed", type=Path)
    parser.add_argument("work", type=Path)
    parser.add_argument("profile", type=Path)
    parser.add_argument("--tech-lef", type=Path)
    parser.add_argument("--reroute-clocks", action="store_true")
    args = parser.parse_args()
    try:
        prepare(args.seed, args.work, args.profile, args.reroute_clocks, args.tech_lef)
    except (OSError, ValueError, KeyError) as exc:
        parser.exit(1, f"Layer-flip setup: {exc}\n")
