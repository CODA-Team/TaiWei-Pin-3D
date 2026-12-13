"""Build the temporary cell-flip view from Innovus CTS handoff files."""

import argparse
import json
import re
from pathlib import Path


def require(condition, message):
    if not condition:
        raise ValueError(message)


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


def paired_master(master, suffixes):
    for src, dest in (suffixes, suffixes[::-1]):
        if master.endswith(src):
            return master[:-len(src)] + dest
    return master


def read_profile(path):
    profile = json.loads(path.read_text())
    suffixes = [profile[k] for k in ("upper_suffix", "lower_suffix")]
    require(all(suffixes) and not any(a.endswith(b) for a, b in (suffixes, suffixes[::-1])),
            "Cell tier suffixes must be distinct and non-overlapping")
    layers = profile["layers"]
    cuts = profile["cuts"]
    pin_layers = set(profile["pin_layers"])
    pg = profile["pg_nets"]
    require(layers and len(set(layers.values())) == len(layers), "Layer mapping must be one-to-one")
    require(pin_layers and pin_layers <= layers.keys(), "Missing pin layer mapping")
    require(cuts and cuts.keys() <= layers.keys(), "Missing cut layer mapping")
    require(all(c["def_layer"] in layers.values() for c in cuts.values()), "Unknown DEF anchor layer")
    require(pg and all(pg.get(v) == k and k != v for k, v in pg.items()), "PG mapping must be reciprocal")
    require(set(profile["precheck_layers"]) <= set(layers.values()), "Unknown anchor precheck layer")
    return profile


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
    # A paired library can use the exact same technology in both passes.
    # A platform with dedicated views must supply both paths together.
    if "harvest_tech" in profile or "route_tech" in profile:
        techs = [(profile_path.parent / profile[key]).resolve(strict=True)
                 for key in ("harvest_tech", "route_tech")]
        require(techs[0] != techs[1], "Omit both technology paths to use the active LEF")
    else:
        require(tech_lef, "Shared technology requires the active tech LEF")
        techs = [tech_lef.resolve(strict=True)] * 2
    for mode, tech in zip(("harvest", "route"), techs):
        require(tech.is_file(), f"Expected regular technology LEF: {tech}")
        (work / f"{mode}.lef.path").write_text(f"{tech}\n")
    (work / "profile.json").write_text(profile_path.read_text())
    for key in ("upper_suffix", "lower_suffix"):
        (work / f"{key}.txt").write_text(profile[key])

    source = (seed / "4_cts.def").read_text()
    if reroute_clocks:
        # run.sh copies 4_cts.* under PA_WORK. Never rewrite the published CTS.
        source, count = clock_routing_input(source)
        print(f"Cell flip: rerouting {count} CTS clock nets in both passes")
        if count:
            (work / "routing_input.def").write_text(source)
    original = placements(source)
    suffixes = (profile["upper_suffix"], profile["lower_suffix"])
    masters = {p[0]: paired_master(p[0], suffixes) for p in original.values()}
    changed = {inst: p[0] for inst, p in original.items() if p[0] != masters[p[0]]}
    require(any(cell.endswith(suffixes[0]) for cell in changed.values()), "CTS has no upper-tier cells")

    def component(rec):
        return re.sub(r"(\s*-\s+\S+\s+)(\S+)", lambda m: m[1] + masters[m[2]], rec[0], count=1)

    def pg_net(rec):
        pg = profile["pg_nets"]
        return re.sub(r"(\s*-\s+)\S+", lambda m: m[1] + pg.get(rec[1], rec[1]), rec[0], count=1)

    flipped = edit_records(edit_records(source, "COMPONENTS", component), "NETS", pg_net)
    require(placements(flipped) == {inst: (masters[p[0]], *p[1:]) for inst, p in original.items()},
            "Master substitution changed placement or orientation")
    require(section(source, "SPECIALNETS")[0] == section(flipped, "SPECIALNETS")[0],
            "Cell flip changed special-net routing")

    # Verify the flat structural Verilog instance inventory against DEF.
    verilog = (seed / "4_cts.v").read_text()
    used = set()
    token = r"(?:\\[^\s]+|[A-Za-z_$][\w$]*)"

    def replace_instance(match):
        master = match[2].removeprefix("\\")
        if master not in masters or master == masters[master]:
            return match[0]
        inst = match[4].removeprefix("\\")
        require(changed.get(inst) == master and inst not in used,
                f"Verilog/DEF master or instance mismatch: {inst} ({master})")
        used.add(inst)
        escaped = "\\" if match[2].startswith("\\") else ""
        return match[1] + escaped + masters[master] + match[3] + match[4] + match[5]

    verilog = re.sub(rf"(?m)^([ \t]*)({token})(\s+)({token})(\s*\()", replace_instance, verilog)
    require(used == changed.keys(), f"Instances missing from Verilog: {sorted(changed.keys() - used)[:20]}")
    sdc = (seed / "4_cts.sdc").read_text()
    swapped = {master: dest for master, dest in masters.items() if master != dest}

    def replace_constraint_master(match):
        token = match[0]
        if token in swapped:
            require(token not in original, f"SDC token names both a master and an instance: {token}")
        return swapped.get(token, token)

    dest = work / "flip"
    dest.mkdir()
    (dest / "4_cts.def").write_text(flipped)
    (dest / "4_cts.v").write_text(verilog)
    (dest / "4_cts.sdc").write_text(re.sub(r"[A-Za-z0-9_$]+", replace_constraint_master, sdc))
    print(f"Cell flip: {len(used)} masters swapped, {len(original)} placements unchanged", flush=True)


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
        parser.exit(1, f"Cell-flip setup: {exc}\n")
