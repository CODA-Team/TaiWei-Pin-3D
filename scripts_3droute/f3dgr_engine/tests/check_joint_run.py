#!/usr/bin/env python3
"""Audit a joint GR run (or its pre-repair directory) against its STA snapshot.

Check engine/joint.{problem,out}, the timing log and the published GR plan.
This does not certify the accuracy of the initial STA snapshot or final DRC.
"""

import argparse
from collections import Counter, namedtuple
import json
import math
from pathlib import Path
import re


InputNet = namedtuple("InputNet", "parent die split count driver")


def check(condition, message):
    if not condition:
        raise ValueError(message)


def read_nets(stream, nets, sites):
    inputs, pins = {}, Counter()
    for _ in range(nets):
        desc, die, split, count = stream.readline().rsplit(None, 3)
        name, parent = desc.split(None, 1)
        parent = json.loads(parent)
        die, split, count = map(int, (die, split, count))
        check(name not in inputs and re.fullmatch(r"n\d+", name) and die in (0, 1)
              and split in (0, 1) and count >= 2, "invalid input subnet")
        drivers = []
        hbt = 0
        for index in range(count):
            kind, tail = stream.readline().split(None, 1)
            driver = tail.rsplit('"', 1)[-1].split(None, 1)[0]
            check(kind in ("I", "B", "H") and driver in ("0", "1"), "invalid terminal")
            if driver == "1":
                drivers.append(index)
            if kind == "H":
                terminal = json.JSONDecoder().raw_decode(tail)[0]
                check(terminal in sites, "unknown mandatory endpoint")
                pins[parent, die, terminal] += 1
                hbt += 1
        check(hbt == split, "input subnet has inconsistent mandatory HBTs")
        check(len(drivers) == 1, "input subnet must have one driver")
        inputs[name] = InputNet(parent, die, split, count, drivers[0])
    check(not stream.read().strip(), "trailing input nets")
    check(Counter((die, name) for (_, die, name) in pins.elements()) ==
          Counter((die, name) for name in sites for die in (0, 1)), "unpaired mandatory HBT")
    check(all(pins[parent, 1-die, name] for parent, die, name in pins),
          "mandatory HBT endpoints have different parents")
    return inputs, pins


def first_site(cell, grid, lattice, unavailable):
    """Invert the integer DBU-to-GCell mapping. A GCell can contain several sites."""
    x0, y0, tile, gx, gy = grid
    ox, oy, dx, dy, nx, ny = lattice
    x, y = cell
    check(0 <= x < gx and 0 <= y < gy, "sharing GCell outside grid")

    def axis(index, origin, offset, step, count):
        lo = origin + index * tile - offset
        return range(max(0, (lo + step - 1) // step), min(count, (lo + tile + step - 1) // step))

    for bx in axis(x, x0, ox, dx, nx):
        for by in axis(y, y0, oy, dy, ny):
            if (bx, by) not in unavailable:
                return bx, by
    raise ValueError("sharing GCell has no unblocked, unoccupied HBT site")


def read_sharing(stream, count, inputs, grid, lattice, unavailable):
    shared, cells = {}, set()
    for _ in range(count):
        name, x, y, u, v = stream.readline().split()
        check(name in inputs and name not in shared and not inputs[name].split,
              "sharing requires a unique same-die net")
        coords = []
        for cell in ((int(x), int(y)), (int(u), int(v))):
            check(cell not in cells, "reused sharing GCell")
            cells.add(cell)
            coords.append(first_site(cell, grid, lattice, unavailable))
        real = []
        for side in range(2):
            size, *indices = map(int, stream.readline().split())
            check(size == len(indices) > 0, "invalid sharing pin count")
            if side == 0:
                check(inputs[name].driver in indices, "sharing driver missing from source")
            real.extend(indices)
        check(sorted(real) == list(range(inputs[name].count)), "sharing lost or duplicated terminals")
        shared[name] = coords
    return shared


def check_routes(stream, inputs, shared, grid, layers, bottom):
    expected = {}
    for name, net in inputs.items():
        die = net.die
        if name in shared:
            expected.update({name+"_0": die, name+"_1": 1-die, name+"_2": die})
        else:
            expected[name] = die
    check(stream.readline().split() == ["PIN3D_ROUTES_V1", str(len(expected))], "subnet count mismatch")
    for _ in range(len(expected)):
        name, count = stream.readline().split()
        check(name in expected and int(count) >= 0, "unexpected or repeated routed subnet")
        die = expected.pop(name)
        for _ in range(int(count)):
            l, x, y, m, u, v = map(int, stream.readline().split())
            check(0 <= min(l,m) <= max(l,m) < layers and (l >= bottom) == (m >= bottom) == die
                  and 0 <= min(x,u) <= max(x,u) < grid[3] and 0 <= min(y,v) <= max(y,v) < grid[4],
                  f"{name} escaped die or grid")
    check(not stream.read().strip(), "trailing route records")


def check_plan(engine, enabled, inputs, sites, pins, shared, lattice):
    stats_path, plan_path = engine/"f3dgr_summary.json", engine/"route_plan.json"
    # Preserve the old log-only diagnostic format when sharing was disabled.
    if not enabled and not stats_path.exists() and not plan_path.exists():
        return
    stats, plan = (json.loads(path.read_text()) for path in (stats_path, plan_path))
    check(stats["metal_sharing"] is enabled and plan["metal_sharing"] is enabled,
          "sharing policy differs from GR log")
    added = 2 * len(shared)
    counts = dict(sharing_nets=len(shared), added_hbts=added, mandatory_hbts=len(sites))
    if enabled or any(key in stats for key in counts):
        check(all(stats.get(key) == value for key, value in counts.items()), "sharing statistics mismatch")
    check(stats["subnets"] == len(inputs) + added and
          stats["hbt_count"] == len(plan["terminals"]) == len(sites) + added, "wrong plan size")
    ox, oy, dx, dy, _, _ = lattice

    def xy(site):
        return ox + site[0]*dx, oy + site[1]*dy

    expected = Counter((parent, die, xy(sites[name])) for parent, die, name in pins.elements())
    journeys = {}
    for name, pair in shared.items():
        net = inputs[name]
        expected.update((net.parent, die, xy(site)) for site in pair for die in (0, 1))
        a, b = map(xy, pair)
        journeys[net.parent] = [(net.die, {a}), (1-net.die, {a, b}), (net.die, {b})]
    actual = Counter()
    terms = {t["id"]: tuple(t["position"]) for t in plan["terminals"]}
    check(len(set(terms.values())) == len(terms) == len(plan["terminals"]), "plan HBT collision")
    for parent in plan["parents"]:
        journey = []
        for sub in parent["subnets"]:
            endpoints = set()
            for tid, pin in sub["pins"]:
                if pin == -1:
                    check(tid in terms, "unknown planned HBT")
                    actual[parent["name"], sub["die"], terms[tid]] += 1
                    endpoints.add(terms[tid])
            journey.append((sub["die"], endpoints))
        if parent["name"] in journeys:
            check(journey == journeys[parent["name"]] and len(parent["subnets"][1]["pins"]) == 2,
                  "wrong borrowed HBT topology")
    check(actual == expected, "wrong HBT parent, side or physical site in plan")


def audit(root):
    with (root / "engine/joint.problem").open() as stream:
        header = stream.readline().split()
        check(len(header) == 10 and header[0] == "PIN3D_JOINT_V1", "wrong input version")
        grid = tuple(map(int, header[2:7]))
        layers, bottom, nets = map(int, header[-3:])
        ox, oy, dx, dy, nx, ny, obstacles, bonds = map(int, stream.readline().split())
        lattice = ox, oy, dx, dy, nx, ny
        check(min(*grid[2:], dx, dy, nx, ny) > 0 and min(obstacles, bonds) >= 0, "invalid grids")
        mask = [tuple(map(int, stream.readline().split())) for _ in range(obstacles + bonds)]
        check(len(set(mask)) == len(mask) and all(0 <= x < nx and 0 <= y < ny for x, y in mask),
              "invalid input mask")
        blocked = set(mask[:obstacles])
        sites = {f"T{i}": xy for i, xy in enumerate(mask[obstacles:])}
        stream.readline()  # X center distances
        stream.readline()  # Y center distances
        metals = []
        for _ in range(layers):
            name, direction, *_ = stream.readline().split()
            metals.append((name, "HV"[int(direction)]))
            stream.readline()  # tracks
            stream.readline()  # capacities
        inputs, pins = read_nets(stream, nets, sites)

    log = (root / "logs/f3dgr-joint.log").read_text().splitlines()

    def entries(tag):
        return [dict(kv.split("=", 1) for kv in line.split()[1:])
                for line in log if line.strip().startswith(tag + " ")]

    [start] = entries("PIN3D_JOINT_INPUT")
    [end] = entries("PIN3D_JOINT_COMPLETE")
    [physical] = entries("[pin3d-final-rc]")
    [coverage] = entries("PIN3D_JOINT_FINAL_RC")
    check(physical == dict(physical="1", trees=str(nets), failed="0", parents=str(nets - bonds))
          and coverage == dict(parents=str(nets - bonds), expected=str(nets - bonds)),
          "final physical parent RC coverage mismatch")
    [summary] = entries("[pin3d-hbt]")
    check([int(start[k]) for k in ("dies", "layers", "bottom", "nets", "bonds")] ==
          [2, layers, bottom, nets, bonds], "input shape mismatch")
    check(int(start["constrained"]) > 0 and int(end["callbacks"]) > 0, "no timing feedback")
    enabled = end["sharing"] == "1"
    added = int(summary["added"])
    check(int(summary["mandatory"]) == bonds and end["sharing"] in ("0", "1")
          and summary["sharing"] == ("on" if enabled else "off")
          and added >= 0 and added % 2 == 0 and (enabled or added == 0)
          and end.get("added", None if enabled else "0") == str(added), "inconsistent sharing result")
    # M1 is pin access only. Every subsequent physical metal gets its own group.
    groups = entries("[grouped-layer]")
    vias = entries("[pin3d-group-via]")
    [hop] = entries("[grouped-hbt-hop]")
    landing = bottom - 2
    check(len(groups) == layers - 1 and len(vias) == layers - 3, "missing or extra groups")
    check([int(v["lower"]) for v in vias] ==
          [i for i in range(layers - 2) if i != landing], "via count or order mismatch")
    cuts = {int(v["lower"]): v for v in vias}
    check(int(hop["landing"]) == landing, "landing layer mismatch")
    for key, field in (("bond_r", "hbt_ohm"), ("bond_c", "hbt_ff")):
        check(math.isclose(float(hop[key]), float(start[field]), rel_tol=5e-6), "HBT RC mismatch")
    snapshots = [line for line in log if "[timing-owner] rc_layers " in line]
    check(snapshots, "missing timing owner RC dump")
    for snapshot in snapshots:
        rows = re.findall(r"(\S+)=\(r=([^,]+),c=([^,]+),die=(\d+),via_r=([^,]+),via_c=([^)]+)\)",
                          snapshot)
        check([r[0] for r in rows] == [m[0] for m in metals], "layer names/order differ")
        levels = Counter()
        for i, group in enumerate(groups):
            name, direction = metals[i + 1]
            die = str(int(i + 1 >= bottom))
            key = (die, direction)
            check([group[k] for k in ("group", "die", "direction", "level", "members")] ==
                  [str(i), die, direction, str(levels[key]), "1"], f"{name} grouping mismatch")
            levels[key] += 1
            _, r, c, sta_die, vr, vc = rows[i + 1]
            # The upstream diagnostic prints %.4g for wires and %.3g for vias.
            check(sta_die == die and all(float(group[k]) > 0 and
                  math.isclose(float(group[k]), float(expected), rel_tol=5.01e-4)
                  for k, expected in (("r", r), ("c", c))), f"{name} wire RC mismatch")
            if i == landing:
                cut_rc = (hop["bond_r"], hop["bond_c"])
            elif i in cuts:
                check(int(cuts[i]["upper"]) == i + 1, f"{name} non-adjacent via")
                cut_rc = (cuts[i]["r"], cuts[i]["c"])
            else:
                continue
            check(all(float(a) >= 0 and math.isclose(float(a), float(b), rel_tol=5.01e-3)
                      for a, b in zip(cut_rc, (vr, vc))), f"{name} via RC mismatch")

    with (root / "engine/joint.out").open() as stream:
        magic, moves, callbacks = stream.readline().split()
        check(magic == "PIN3D_JOINT_ROUTES_V1" and callbacks == end["callbacks"] and
              summary["moved"] == moves == end["moves"], "inconsistent move or callback counts")
        moved = set()
        check(0 <= int(moves) <= bonds, "invalid HBT move count")
        for _ in range(int(moves)):
            name, *coords = stream.readline().split()
            ax, ay, x, y = map(int, coords)
            check(name in sites and name not in moved, "unknown or duplicate HBT move")
            bx, by = sites[name]
            check((ax, ay) == (ox + bx * dx, oy + by * dy) and (ax, ay) != (x, y),
                  f"{name} stale or empty move")
            u, rx = divmod(x - ox, dx)
            v, ry = divmod(y - oy, dy)
            check(rx == ry == 0 and 0 <= u < nx and 0 <= v < ny and (u, v) not in blocked,
                  f"{name} blocked or off grid")
            moved.add(name)
            sites[name] = (u, v)
        check(len(set(sites.values())) == bonds, "HBT site collision")
        shared = {}
        if enabled:
            check(stream.readline().split() == ["PIN3D_SHARING_V1", str(added // 2)],
                  "wrong sharing header or HBT count")
            shared = read_sharing(stream, added // 2, inputs, grid, lattice, blocked | set(sites.values()))
        check_routes(stream, inputs, shared, grid, layers, bottom)
    check_plan(root/"engine", enabled, inputs, sites, pins, shared, lattice)
    print(f"PASS {root}: {len(groups)} metals, {len(vias)} internal cuts, "
          f"{bonds} mandatory HBTs, {moves} moved, sharing {summary['sharing']}, "
          f"{len(shared)} sharing nets, {added} extra HBTs, {callbacks} STA callbacks")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runs", type=Path, nargs="+")
    for run in parser.parse_args().runs:
        audit(run)
