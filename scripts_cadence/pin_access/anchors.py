"""Harvest access vias, seed FIXED anchors, and audit the Innovus checkpoints."""

import argparse
from collections import Counter, defaultdict
import csv
from decimal import Decimal
import json
from pathlib import Path
import re
import sys

from views import edit_records, name, net_connections, placements, records, require, section, units


NUMBERS = re.compile(r"[-+]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][-+]?\d+)?")
MARKER = re.compile(r"^\w+: \( (.+?) \)(.+)\( (\S+) \)$")


def read_rows(path):
    with path.open(newline="") as source:
        for row in csv.DictReader(source, delimiter="\t", quoting=csv.QUOTE_NONE):
            require(None not in row and None not in row.values(), f"Malformed TSV row in {path}")
            yield row


def write_json(path, data):
    path.write_text(json.dumps(data, indent=2) + "\n")


def dbu_numbers(text, dbu):
    values = tuple(Decimal(v) * dbu for v in NUMBERS.findall(text))
    require(all(abs(v - round(v)) < Decimal("0.000001") for v in values),
            f"Off-DBU coordinate at {dbu} units per micron: {text}")
    return tuple(round(v) for v in values)


def rectangles(text, dbu):
    values = dbu_numbers(text, dbu)
    require(values and len(values) % 4 == 0, f"Malformed rectangle list: {text}")
    return tuple(values[i:i + 4] for i in range(0, len(values), 4))


def contact(a, b, positive=False):
    x = min(a[2], b[2]) - max(a[0], b[0])
    y = min(a[3], b[3]) - max(a[1], b[1])
    return x > 0 and y > 0 if positive else x >= 0 and y >= 0


def via_rows(prefix, dbu, cuts=None):
    for row in read_rows(Path(f"{prefix}.vias.tsv")):
        row["net"] = name(row["net"])
        cut = row["cut_layer"]
        if cuts is not None and cut not in cuts:
            continue
        point = dbu_numbers(row["point"], dbu)
        require(len(point) == 2, f"Malformed via point: {row['point']}")
        shapes = tuple(sorted(
            (row[f"{side}_layer"], tuple(sorted(rectangles(row[f"{side}_rects"], dbu))))
            for side in ("bot", "cut", "top")
        ))
        yield (row["net"], row["master"], point, cut), row["status"].lower(), shapes


def pins(prefix, dbu, pin_layers):
    result = defaultdict(set)
    for row in read_rows(prefix.with_suffix(".pins.tsv")):
        key = tuple(name(row[k]) for k in ("net", "instance", "pin"))
        shapes = result[key]
        if row["layer"] in pin_layers:
            shapes.update((row["layer"], rect) for rect in rectangles(row["rect"], dbu))
    require(result, f"No target instance pins were recorded: {prefix}")
    return result


def check_pin_access(prefix, target_pins, dbu, report, layer_names, connections):
    access_shapes = defaultdict(set)
    for (net, _, _, cut), _, shapes in via_rows(prefix, dbu):
        for layer, boxes in shapes:
            if layer != cut and layer in layer_names:
                access_shapes[net, layer].update(boxes)
    for row in read_rows(prefix.with_suffix(".wires.tsv")):
        if row["layer"] in layer_names:
            access_shapes[name(row["net"]), row["layer"]].update(rectangles(row["rect"], dbu))

    # Unused output pins can appear as one-terminal nets. Keep their pin
    # geometry in the flip audit, but there is no second endpoint to route.
    missing = []
    singletons = []
    for (net, inst, pin), pin_shapes in target_pins.items():
        endpoints = connections.get(net, ())
        require((inst, pin) in endpoints, f"Pin absent from DEF net {net}: {inst}/{pin}")
        if len(endpoints) == 1:
            singletons.append((net, inst, pin))
            continue
        if not any(contact(rect, box) for layer, rect in pin_shapes for box in access_shapes[net, layer]):
            missing.append((net, inst, pin))
    report["single_terminal_pins"] = sorted(singletons)
    report["target_pins"] = len(target_pins) - len(singletons)
    report["accessed_pins"] = report["target_pins"] - len(missing)
    report["missing_pins"] = missing


def drc_markers(path):
    text = path.read_text()
    lines = text.splitlines()
    markers = []
    for i, line in enumerate(lines):
        match = MARKER.match(line)
        if match:
            require(i + 1 < len(lines) and lines[i + 1].startswith("Bounds : "),
                    f"Missing marker bounds in {path}")
            markers.append((match[3], match[1], match[2].strip(), lines[i + 1]))
    total = re.search(r"Total Violations\s*:\s*(\d+)", text)
    if total:
        require(len(markers) == int(total[1]), f"Unexpected DRC marker count in {path}")
    else:
        require(not markers and "No DRC violations were found" in text, f"Incomplete DRC report: {path}")
    return markers


def drc_counts(prefix, layers=None, check_cut_spacing=False):
    result = {}
    for scope in ("signals", "all"):
        markers = drc_markers(prefix.with_suffix(f".{scope}.rpt"))
        bad = [m for m in markers if layers is None or m[0] in layers
               or (check_cut_spacing and "Cut Spacing" in m[1])]
        result[scope] = {"total": len(markers), "checked_layers": len(bad)}
    return result


def check_connectivity(prefix, skipped=()):
    path = prefix.with_suffix(".connectivity.rpt")
    text = path.read_text()
    skipped = set(skipped)
    summary = re.search(r"Begin Summary\n(.*?)\nEnd Summary", text, re.S)
    require(summary, f"Incomplete connectivity report: {path}")
    if summary[1].strip() == "Found no problems or warnings.":
        return 0

    untracked = []
    problems = re.findall(r"^Net (.+?): (.+)$", text, re.M)
    for net, issue in problems:
        if issue != "no routing" or name(net) not in skipped:
            untracked.append((net, issue))
    allowed = (r"\s*(\d+) Problem\(s\) \(IMPVFC-98\): Net has no global routing and no special routing\."
               r"\s+(\d+) total info\(s\) created\.\s*")
    count = re.fullmatch(allowed, summary[1])
    require(not untracked and count and len(problems) == int(count[1]) == int(count[2]),
            f"Unexpected connectivity diagnostics in {path}: {untracked[:10]}")
    return len(problems)


def expect_placements(reference, imported, label):
    for inst in reference.keys() | imported.keys():
        require(reference.get(inst) == imported.get(inst),
                f"{label} moved, reoriented or replaced {inst}: {reference.get(inst)} -> {imported.get(inst)}")


def endpoint_aliases(source_text, destination_text, source_nets):
    source = net_connections(source_text)
    dest = net_connections(destination_text)
    by_terms = defaultdict(list)
    for net, terminals in dest.items():
        by_terms[terminals].append(net)
    aliases = {}
    for net in sorted(set(source_nets)):
        endpoints = source.get(net)
        require(endpoints, f"No source endpoints for target net {net}")
        if dest.get(net) == endpoints:
            aliases[net] = net
        else:
            matches = by_terms[endpoints]
            require(len(matches) == 1, f"Ambiguous or missing destination net for {net}: {matches}")
            aliases[net] = matches[0]
    require(len(set(aliases.values())) == len(aliases), "More than one source net maps to the same destination")
    return aliases


def via_records(text):
    match = section(text, "VIAS", optional=True)
    return {entry[1]: entry for entry in records(match)} if match else {}


def transpose_via(entry, destination, profile, allowed_cut):
    layers = profile["layers"]
    suffix = profile["via_suffix"]
    props = entry[2]
    match = re.search(r"(\+\s+LAYERS\s+)(\S+)\s+(\S+)\s+(\S+)", props)
    if match:
        require(match[3] == allowed_cut, f"Unexpected source cut layer on {entry[1]}: {match[3]}")
        mapped_layers = " ".join(layers[match[i]] for i in (4, 3, 2))
        props = props[:match.start()] + match[1] + mapped_layers + props[match.end():]
        for field in ("ENCLOSURE", "OFFSET"):
            props = re.sub(
                rf"(\+\s+{field}\s+)(-?\d+)\s+(-?\d+)\s+(-?\d+)\s+(-?\d+)",
                lambda m: m[1] + " ".join(m[i] for i in (4, 5, 2, 3)), props,
            )
        props, n = re.subn(r"(\+\s+VIARULE\s+)(\S+)", lambda m: m[1] + m[2] + suffix, props)
        require(n == 1, f"Expected one generated VIARULE on {entry[1]}")
    else:
        # An explicit DEF via uses absolute local rectangles and no VIARULE.
        used = set()

        def replace_rect(match):
            used.add(match[2])
            return match[1] + layers[match[2]]

        props = re.sub(r"(\+\s+RECT\s+)(\S+)", replace_rect, props)
        require(len(used) == 3 and allowed_cut in used and "+ VIARULE" not in props,
                f"Unsupported DEF via definition: {entry[1]}")
    return f"  - {destination}{props};"


def inject_vias(text, added):
    if not added:
        return text
    match = section(text, "VIAS", optional=True)
    new_entries = "\n".join(added)
    if match:
        count = int(match[1]) + len(added)
        return (text[:match.start()] + f"VIAS {count} ;{match[2]}{new_entries}\nEND VIAS"
                + text[match.end():])
    # VIAS precedes components and nets in the generated DEF.
    offset = section(text, "COMPONENTS").start()
    return text[:offset] + f"VIAS {len(added)} ;\n{new_entries}\nEND VIAS\n\n" + text[offset:]


def select_anchors(prefix, target_pins, dbu, cuts):
    pin_rects = defaultdict(set)
    for (net, _, _), shapes in target_pins.items():
        for layer, rect in shapes:
            pin_rects[net, layer].add(rect)
    for key, _, shapes in via_rows(prefix, dbu, cuts):
        net, _, _, cut = key
        pin_layer = cuts[cut].get("pin_layer")
        if pin_layer is None or any(
            contact(pad, rect, positive=True)
            for layer, pads in shapes if layer == pin_layer for pad in pads
            for rect in pin_rects[net, pin_layer]
        ):
            yield key, shapes


def map_anchors(work, seed_dir, profile):
    prefix = work / "harvest"
    seed = (seed_dir / "4_cts.def").read_text()
    harvested = prefix.with_suffix(".def").read_text()
    flipped = (work / "flip" / "4_cts.def").read_text()
    dbu = units(seed)
    require(dbu == units(harvested), "Pass 1 DEF units differ from CTS")
    expect_placements(placements(flipped), placements(harvested), "Pass 1")
    pin_layers = set(profile["pin_layers"])
    target_pins = pins(prefix, dbu, pin_layers)

    report = {"drc": drc_counts(prefix, pin_layers | profile["cuts"].keys())}
    skipped = [name(row["net"]) for row in read_rows(prefix.with_suffix(".skipped.tsv"))]
    report["skipped_nets"] = len(skipped)
    report["expected_unrouted_nets"] = check_connectivity(prefix, skipped)
    check_pin_access(prefix, target_pins, dbu, report, pin_layers, net_connections(harvested))
    write_json(work / "harvest_audit.json", report)
    require(not report["missing_pins"], f"Pass 1 left {len(report['missing_pins'])} target pins without access")
    require(not any(x["checked_layers"] for x in report["drc"].values()), "Pass 1 access-layer DRC failed")

    chosen = list(select_anchors(prefix, target_pins, dbu, profile["cuts"]))
    require(chosen, "Pass 1 produced no access anchors")
    aliases = endpoint_aliases(harvested, seed, [k[0] for k, _ in chosen] + [k[0] for k in target_pins])
    harvest_defs = via_records(harvested)
    seed_defs = via_records(seed)
    layers = profile["layers"]
    cuts = profile["cuts"]
    added = {}
    by_net = defaultdict(list)
    anchors = []
    centers = defaultdict(list)
    for (source_net, master, point, cut), shapes in chosen:
        net = aliases[source_net]
        destination = master + profile["via_suffix"]
        require(destination not in seed_defs, f"Mapped via name collides with CTS via {destination}")
        if master in harvest_defs and destination not in added:
            added[destination] = transpose_via(harvest_defs[master], destination, profile, cut)
        cut_layer = layers[cut]
        geometry = {layers[layer]: rects for layer, rects in shapes}
        require(cuts[cut]["def_layer"] in geometry, f"DEF anchor layer is not incident to {destination}")
        anchor = {"net": net, "master": destination, "point": point, "cut": cut_layer,
                  "geometry": geometry, "required": "pin_layer" not in cuts[cut]}
        anchors.append(anchor)
        centers[(cut_layer, point)].append((net, destination))
        x, y = point
        layer = cuts[cut]["def_layer"]
        by_net[net].append(f"\n  + FIXED {layer} ( {x} {y} ) {destination}")

    report["anchors"] = len(anchors)
    report["anchors_by_cut"] = dict(Counter(a["cut"] for a in anchors))
    report["net_aliases"] = {a: b for a, b in aliases.items() if a != b}
    report["via_center_collisions"] = [
        (cut, point, entries) for (cut, point), entries in centers.items() if len(entries) > 1
    ]
    write_json(work / "harvest_audit.json", report)
    require(not report["via_center_collisions"], "Mapped anchors collide at the same cut and coordinate")

    write_json(work / "anchors.json", anchors)
    write_json(work / "harvest_pin_shapes.json", [
        [aliases[net], inst, pin, sorted((layers[layer], rect) for layer, rect in shapes)]
        for (net, inst, pin), shapes in target_pins.items()
    ])

    def insert(entry):
        anchors = by_net.get(name(entry[1]))
        return entry[0][:-1] + "".join(anchors) + " ;" if anchors else entry[0]

    seeded = edit_records(inject_vias(seed, added.values()), "NETS", insert)
    for label in ("COMPONENTS", "SPECIALNETS"):
        require(section(seeded, label)[0] == section(seed, label)[0],
                f"Anchor injection changed CTS {label}")
    (work / "seeded.def").write_text(seeded)
    print(f"Pass 1: {report['accessed_pins']}/{report['target_pins']} pins accessed,"
          f" {len(anchors)} anchors mapped ({len(report['net_aliases'])} renamed nets)")


def load_anchors(work):
    return json.loads((work / "anchors.json").read_text())


def compare_anchors(prefix, anchors, dbu, aliases):
    cuts = {a["cut"] for a in anchors}
    actual = defaultdict(list)
    for (net, master, point, cut), status, geometry in via_rows(prefix, dbu, cuts):
        actual[point, cut].append(
            {"net": aliases.get(net, net), "master": master, "status": status,
             "geometry": dict(geometry)}
        )

    report = {"expected": len(anchors), "geometry_exact": 0, "fixed_exact": 0, "changed": []}
    for anchor in anchors:
        key = (tuple(anchor["point"]), anchor["cut"])
        at_site = actual[key]
        expected = {layer: tuple(map(tuple, boxes)) for layer, boxes in anchor["geometry"].items()}
        exact = [entry for entry in at_site if entry["net"] == anchor["net"]
                 and entry["master"] == anchor["master"] and entry["geometry"] == expected]
        if len(exact) == 1:
            report["geometry_exact"] += 1
        if len(exact) == 1 and exact[0]["status"] == "fixed" and len(at_site) == 1:
            report["fixed_exact"] += 1
        else:
            report["changed"].append({
                "expected": anchor, "vias_at_site": at_site,
                "reason": "multiple_vias" if len(at_site) > 1 else
                          "missing_or_replaced" if not exact else "status_changed",
            })
    return report


def expected_pins(work):
    return {
        (net, inst, pin): {(layer, tuple(rect)) for layer, rect in boxes}
        for net, inst, pin, boxes in json.loads((work / "harvest_pin_shapes.json").read_text())
    }


def get_route_checks(work, prefix, def_text, seed, anchors, check_wires):
    dbu = units(seed)
    require(units(def_text) == dbu, f"{prefix.name} DEF DBU differ from CTS")
    expect_placements(placements(seed), placements(def_text), prefix.name)
    expected = expected_pins(work)
    pin_layers = {layer for shapes in expected.values() for layer, _ in shapes}
    actual_pins = pins(prefix, dbu, pin_layers)
    # Anchor nets also include any harvested low-cut vias away from target pins.
    cut_layers = {a["cut"] for a in anchors}
    local_nets = set(k[0] for k in actual_pins)
    local_nets.update(key[0] for key, _, _ in via_rows(prefix, dbu, cut_layers))
    aliases = endpoint_aliases(def_text, seed, local_nets)
    comparable_pins = {(aliases[n], i, p): shapes for (n, i, p), shapes in actual_pins.items()}
    pin_differences = sorted(k for k in expected.keys() | comparable_pins.keys()
                             if not expected.get(k) or expected.get(k) != comparable_pins.get(k))

    report = compare_anchors(prefix, anchors, dbu, aliases)
    report["pin_geometry_mismatches"] = pin_differences
    if check_wires:
        check_pin_access(prefix, actual_pins, dbu, report, pin_layers, net_connections(def_text))
    return report


def precheck(work, seed, profile):
    prefix = work / "injected"
    anchors = load_anchors(work)
    report = get_route_checks(work, prefix, prefix.with_suffix(".def").read_text(),
                              seed, anchors, check_wires=False)
    report["drc"] = drc_counts(prefix, set(profile["precheck_layers"]), check_cut_spacing=True)
    write_json(work / "injected_audit.json", report)
    require(not report["pin_geometry_mismatches"], "Flipped pin geometry does not match original CTS")
    require(not report["changed"], f"{len(report['changed'])} mapped anchors failed FIXED geometry audit")
    require(not any(x["checked_layers"] for x in report["drc"].values()), "Injected anchor-layer DRC failed")
    print(f"Pass 2 input: {report['fixed_exact']}/{report['expected']} anchors match FIXED geometry")


def check_restored_routing(work, dbu):
    def wires(path):
        return Counter((name(row["net"]), row["layer"], rectangles(row["rect"], dbu))
                       for row in read_rows(path))

    for suffix in ("", ".pg"):
        routed = work / f"routed{suffix}"
        restored = work / f"restored{suffix}"
        require(wires(Path(f"{routed}.wires.tsv")) == wires(Path(f"{restored}.wires.tsv")),
                f"ENC restore changed {suffix or 'signal'} wire geometry")
        require(Counter(via_rows(routed, dbu)) == Counter(via_rows(restored, dbu)),
                f"ENC restore changed {suffix or 'signal'} vias")


def final_audit(work, seed):
    anchors = load_anchors(work)
    reports = {}
    for label, def_path in (("routed", work / "output" / "5_route.def"),
                            ("restored", work / "restored.def")):
        prefix = work / label
        report = get_route_checks(work, prefix, def_path.read_text(), seed, anchors, check_wires=True)
        report["drc"] = drc_counts(prefix)
        reports[label] = report
    write_json(work / "final_audit.json", reports)

    for label, report in reports.items():
        check_connectivity(work / label)
        require(not report["pin_geometry_mismatches"], f"{label}: target pin geometry changed")
        require(not report["missing_pins"], f"{label}: {len(report['missing_pins'])} target pins lack access")
        require(not any(e["expected"]["required"] or e["reason"] == "multiple_vias" for e in report["changed"]),
                f"{label}: required FIXED anchors changed or via sites collide")

    for scope in ("signals", "all"):
        routed = drc_markers(work / f"routed.{scope}.rpt")
        restored = drc_markers(work / f"restored.{scope}.rpt")
        require(Counter(routed) == Counter(restored), f"ENC restore changed {scope} DRC markers")
    require(reports["routed"] == reports["restored"], "ENC restore changed the pin or anchor audit")
    check_restored_routing(work, units(seed))
    report = reports["restored"]
    for label in reports:
        reports[label]["connectivity"] = "clean"
    write_json(work / "final_audit.json", reports)

    print(f"Pass 2 and ENC restore: {report['accessed_pins']}/{report['target_pins']} pins accessed,"
          f" {report['fixed_exact']}/{report['expected']} anchors still FIXED,"
          f" signal/all-net DRC {report['drc']['signals']['total']}/{report['drc']['all']['total']},"
          " connectivity clean")
    if report["changed"] or report["drc"]["all"]["total"]:
        print(f"WARN: {len(report['changed'])} supplemental anchor changes or residual DRC;"
              f" see {work / 'final_audit.json'}", file=sys.stderr)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("map", "precheck", "final"))
    parser.add_argument("work", type=Path)
    args = parser.parse_args()
    work = args.work
    try:
        profile = json.loads((work / "profile.json").read_text())
        if args.operation == "map":
            map_anchors(work, work / "cts", profile)
        else:
            source = (work / "cts" / "4_cts.def").read_text()
            if args.operation == "precheck":
                precheck(work, source, profile)
            else:
                final_audit(work, source)
    except (OSError, ValueError, KeyError) as exc:
        parser.exit(1, f"Pin-access {args.operation}: {exc}\n")
