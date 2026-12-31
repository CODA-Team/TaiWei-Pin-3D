#!/usr/bin/env python3
"""Read-only audit of the GR, HBT, and passive RC lineage across repair steps.

Consumes a complete run directory. No OpenROAD, F3DGR build, or design libraries
are required. This does not replace DRT, physical handoff, or final extracted STA.
"""
import argparse
from collections import defaultdict
import hashlib
import json
import math
import mmap
from pathlib import Path
import struct

from check_joint_run import audit as audit_full, check, check_plan, read_nets, read_sharing


def load(path):
    return json.loads(path.read_text())


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def checkpoint(stage):
    sealed = load(stage/"engine/incremental.sha256.json")
    required = {"adapter.json", "merged_design.json", "engine/joint.problem", "engine/joint.rc",
                "engine/joint.routes", "engine/hbt_sharing.json", "engine/route_plan.json"}
    for entry in ("engine/routed_design.json", "engine/joint.out.local", "engine/joint.out.points"):
        if (stage/entry).exists():
            required.add(entry)
    check(sealed["version"] == 1 and required == sealed["sha256"].keys(), "incomplete checkpoint")
    for entry in required:
        check(not (stage/entry).is_symlink() and digest(stage/entry) == sealed["sha256"][entry],
              f"corrupt {stage/entry}")


def rc_records(path, expected):
    """Verify the independent binary encoding in joint_rc.hpp, by physical pin name."""
    rows = {}
    with path.open("rb") as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as data:
        def take(fmt):
            size = struct.calcsize(fmt)
            raw = data.read(size)
            check(len(raw) == size, "truncated RC record")
            return struct.unpack(fmt, raw)

        def text():
            length, = take("=I")
            value = data.read(length)
            check(len(value) == length, "truncated RC name")
            return value.decode()

        magic, count = take("=QI")
        check(magic == 0x50494E3344524301 and count == len(expected), "invalid RC coverage")
        for _ in range(count):
            start = data.tell()
            name = text()
            n, = take("=I")
            check(name in expected and name not in rows and 0 < n <= len(data)//12,
                  f"bad RC parent {name}")
            pins = set()
            for i in range(n):
                cap, = take("=d")
                key = text()
                check(math.isfinite(cap) and cap >= 0 and (i or key == expected[name][0]),
                      f"invalid RC driver or capacitance on {name}")
                if key:
                    check(key not in pins, f"duplicate RC pin on {name}")
                    pins.add(key)
            check(pins == expected[name][1], f"RC pin mismatch on {name}")
            # n-1 resistors plus acyclicity prove connectivity.
            parent = list(range(n))

            def find(node):
                while node != parent[node]:
                    parent[node] = parent[parent[node]]
                    node = parent[node]
                return node

            for _ in range(n-1):
                a, b, ohm = take("=IId")
                check(max(a,b) < n and math.isfinite(ohm) and ohm >= 0 and find(a) != find(b),
                      f"bad RC tree on {name}")
                parent[find(a)] = find(b)
            rows[name] = hashlib.sha256(data[start:data.tell()]).digest()
        check(data.tell() == len(data), "trailing RC data")
    return rows


def routes(stream, dies, grid, levels, bottom):
    """Index each set of physical route segments by its pre-sharing input key."""
    check(stream.readline().split() == ["PIN3D_ROUTES_V1", str(len(dies))], "bad route count")
    result = {}
    for _ in dies:
        key, n = stream.readline().split()
        check(key in dies and key not in result and int(n) >= 0, f"unexpected route {key}")
        segments = []
        for _ in range(int(n)):
            a, x, y, b, u, v = map(int, stream.readline().split())
            check(0 <= min(a,b) <= max(a,b) < levels and (a >= bottom) == (b >= bottom) == dies[key]
                  and 0 <= min(x,u) <= max(x,u) < grid[3] and 0 <= min(y,v) <= max(y,v) < grid[4]
                  and (a != b) + (x != u) + (y != v) == 1, f"illegal route segment on {key}")
            segments.append((a,x,y,b,u,v))
        result[key] = tuple(sorted(segments))
    check(not stream.read().strip(), "trailing route records")
    return result


def audit_stage(root, previous=None):
    engine = root/"engine"
    plan = load(engine/"route_plan.json")
    enabled = plan["metal_sharing"]
    parents = {p["name"]: p for p in plan["parents"]}
    check(len(parents) == len(plan["parents"]), "duplicate electrical parent")
    terms = {t["id"]: tuple(t["position"]) for t in plan["terminals"]}
    delta = load(engine/"incremental.json") if previous is not None else None
    active = set(delta["active_parents"]) if delta is not None else set(parents)
    retained = parents.keys() - active
    check(active <= parents.keys(), "unknown active parent")
    aliases = {t["name"]: t["name"] for t in plan["terminals"][:sum(p["cross_die"] for p in parents.values())]}
    if delta is not None:
        check(set(delta["aliases"]) == set(aliases) and len(set(delta["aliases"].values())) == len(aliases)
              and len(delta["active_parents"]) == len(active)
              and delta["retained_parents"] == len(retained), "bad incremental partition")
        aliases = delta["aliases"]
    with (engine/"joint.problem").open() as stream:
        header = stream.readline().split()
        check(len(header) == 10 and header[0] == "PIN3D_JOINT_V1", "bad joint problem")
        grid = tuple(map(int, header[2:7]))
        levels, bottom, nets = map(int, header[-3:])
        ox, oy, dx, dy, nx, ny, obstacles, bonds = map(int, stream.readline().split())
        lattice = ox, oy, dx, dy, nx, ny
        mask = [tuple(map(int, stream.readline().split())) for _ in range(obstacles+bonds)]
        check(len(set(mask)) == len(mask) and min(dx,dy,nx,ny,grid[2]) > 0 and
              all(0 <= x < nx and 0 <= y < ny for x,y in mask), "invalid HBT seed or mask")
        blocked = set(mask[:obstacles])
        seeds = {f"T{i}": xy for i,xy in enumerate(mask[obstacles:])}
        for _ in range(2+3*levels):
            stream.readline()
        inputs, hbt_pins = read_nets(stream, nets, set(aliases.values()))
    keys = defaultdict(list)
    for key, net in inputs.items():
        keys[net.parent].append(key)
    check(keys.keys() == parents.keys(), "input parent set mismatch")
    selected = {k: net for k, net in inputs.items() if net.parent in active}
    check(len(selected) == len(active)+bonds, "bad number of active mandatory bonds")
    if delta is not None:
        check(sorted((engine/"active.txt").read_text().split()) == sorted(selected)
              and len(selected) == delta["active_subnets"] and bonds == delta["active_hbts"],
              "active subnet list mismatch")
    log = (root/"logs/f3dgr-joint.log").read_text().splitlines()
    total = len(parents)
    if delta is not None:
        replay = f"PIN3D_JOINT_RC_REPLAY retained={len(retained)} active={len(active)} total={total}"
        check([s for s in log if s.startswith("PIN3D_JOINT_RC_REPLAY ")] == [replay],
              "RC replay count mismatch")
    coverage = f"PIN3D_JOINT_FINAL_RC parents={total} expected={total}"
    check([s for s in log if s.startswith("PIN3D_JOINT_FINAL_RC ")] == [coverage],
          "partial RC injection")
    physical = [line.strip() for line in log if line.strip().startswith("[pin3d-final-rc] ")]
    expected = f"[pin3d-final-rc] physical=1 trees={len(selected)} failed=0 parents={len(active)}"
    check(physical == ([expected] if active else []), "active physical RC count mismatch")

    def site(x,y):
        i, rx = divmod(x-ox,dx)
        j, ry = divmod(y-oy,dy)
        check(rx == ry == 0 and 0 <= i < nx and 0 <= j < ny, "HBT off lattice")
        return i,j

    by_name = {t["name"]: site(*t["position"]) for t in plan["terminals"]}
    sites = {alias: by_name[name] for name,alias in aliases.items()}
    for parent, _, alias in hbt_pins:
        check((alias in seeds) == (parent in active) and (sites[alias] in blocked) == (parent in retained),
              f"wrong fixed/movable HBT status on {parent}")
    shared, portals, reserved = {}, set(), set()
    for row in load(engine/"hbt_sharing.json"):
        name, key = row["parent"], row["key"]
        xy = [terms[k] for k in row["terminals"]]
        check(keys[name] == [key] and key not in shared and row["home"] == inputs[key].die
              and len(xy) == 2 and row["cells"] == [[(x-grid[0])//grid[2],(y-grid[1])//grid[2]]
                                                     for x,y in xy], f"invalid borrowing on {name}")
        shared[key] = [site(*p) for p in xy]
        cells = set(map(tuple, row["cells"]))
        check(len(cells) == 2 and cells.isdisjoint(portals), f"reused sharing GCell on {name}")
        portals.update(cells)
        if name in retained:
            reserved.update(cells)
            check(set(shared[key]) <= blocked and delta["retained_borrow_sites"][key] == list(map(list,xy)),
                  f"unreserved retained HBTs on {name}")
    # The initial implementation blocked all sites in each retained portal.
    # Newer runs reserve GCells separately for optional excursions only.
    portal_path = engine/"retained_portals.txt"
    retained_log = [s for s in log if s.startswith("PIN3D_JOINT_RETAINED ")]
    if portal_path.exists() or retained_log:
        actual = [tuple(map(int, line.split())) for line in portal_path.read_text().splitlines()]
        check(sorted(actual) == sorted(reserved), "retained portal list mismatch")
        expected = f"PIN3D_JOINT_RETAINED boxes={nets-len(selected)} portals={len(reserved)}"
        check(retained_log == [expected], "retained subnet and portal counts mismatch")
    check_plan(engine, enabled, inputs, sites, hbt_pins, shared, lattice)
    legs, dies, active_dies = {}, {}, {}
    for name, p in parents.items():
        group = keys[name]
        if group[0] in shared:
            group = [group[0]+"_"+str(i) for i in range(3)]
        check(len(group) == len(p["subnets"]), f"subnet count mismatch on {name}")
        legs[name] = group
        for key, sub in zip(group,p["subnets"]):
            dies[key] = sub["die"]
            if name in active:
                active_dies[key] = sub["die"]
    with (engine/"joint.routes").open() as stream:
        merged = routes(stream, dies, grid, levels, bottom)
    with (engine/"joint.out").open() as stream:
        magic, count, calls = stream.readline().split()
        check(magic == "PIN3D_JOINT_ROUTES_V1" and 0 <= int(count) <= bonds and int(calls)>0,
              "bad raw solution")
        moved = set()
        for _ in range(int(count)):
            alias, *coords = stream.readline().split()
            x,y,u,v = map(int,coords)
            check(alias not in moved and seeds[alias] == site(x,y) and (x,y) != (u,v),
                  f"bad mandatory HBT move on {alias}")
            moved.add(alias)
            seeds[alias] = site(u,v)
        check(all(sites[k] == v for k,v in seeds.items()), "active HBT result mismatch")
        used = {k: pair for k, pair in shared.items() if k in selected}
        complete = (f"PIN3D_JOINT_COMPLETE callbacks={calls} moves={count}"
                    f" sharing={int(enabled)} added={2*len(used)}")
        check([s for s in log if s.startswith("PIN3D_JOINT_COMPLETE ")] == [complete],
              "active move, sharing or callback count mismatch")
        if enabled:
            check(stream.readline().split() == ["PIN3D_SHARING_V1",str(len(used))],
                  "bad active borrowing count")
            check(read_sharing(stream, len(used), selected, grid, lattice, blocked | set(sites.values()))
                  == used, "active borrowing result mismatch")
        raw = routes(stream, active_dies, grid, levels, bottom)
        check(all(raw[k] == merged[k] for k in raw), "active segments differ from raw output")

    # Normalize all indices into stable electrical names and absolute DBU
    # coordinates. Sorting endpoint sets tolerates legitimate OpenDB reordering.
    refs = load(root/"adapter.json")["pins"]
    expected_pins, snapshot = {}, {}
    for name,p in parents.items():
        real, drivers, components = set(), [], []
        for sub,key in zip(p["subnets"],legs[name]):
            pins, coords = [], []
            for i,j in sub["pins"]:
                if j == -1:
                    coords.append(terms[i])
                    continue
                ref = refs[f"{i}:{j}"]
                pin = (f"I{len(ref['inst'].encode())}:{ref['inst']}{ref['pin']}"
                       if ref["kind"] == "iterm" else "B"+ref["name"])
                check(pin not in real, f"duplicate pin on {name}")
                pins.append(pin)
                real.add(pin)
                if ref["driver"]:
                    drivers.append(pin)
            components.append((sub["die"], sorted(pins), sorted(coords), sub["guides"], merged[key]))
        check(len(drivers) == 1, f"wrong driver count on {name}")
        expected_pins[name] = (drivers[0],real)
        snapshot[name] = hashlib.sha256(json.dumps(components, sort_keys=True).encode()).digest()
    rc = rc_records(engine/"joint.rc", expected_pins)
    result = {name: (snapshot[name],rc[name]) for name in parents}
    for name in retained:
        check(previous.get(name) == result[name], f"retained geometry, connectivity or RC changed on {name}")
    print(f"PASS {root}: active={len(active)} retained={len(retained)} RC={total} HBT={len(terms)}")
    return result


def audit(root):
    root = Path(root)
    meta = load(root/"run.json")
    steps = meta["repair"]["stages"]
    names = [s["step"] for s in steps]
    choices = [("design",), ("timing",), ("design", "timing")]
    check(any(names == [tier+"_"+s for tier in ("upper", "bottom") for s in enabled]
              for enabled in choices), "unexpected repair sequence")
    expected = meta["input_sha256"]
    previous = None
    for i, row in enumerate([*steps, None]):
        stage = root if row is None else root/Path(row["directory"]).name
        info = load(stage/"run.json")
        checkpoint(stage)
        if previous is None or info.get("incremental", {}).get("fallback"):
            audit_full(stage)
            previous = None
        if row:
            check(info["status"] == "repaired" and info["repair_step"] == row["step"]
                  and info["input_sha256"] == expected, f"broken repair chain at {stage}")
            folder = (root if i == len(steps)-1 else stage) / "repaired"
            expected = {f: digest(folder/f) for f in ("4_cts.def", "4_cts.v", "4_cts.sdc")}
            check(expected == row["sha256"] == info["output_sha256"], f"repair output mismatch at {stage}")
            check(f"PIN3D_JOINT_REPAIR_STEP step={row['step']}" in
                  (stage/"logs/f3dgr-joint.log").read_text().splitlines(), "wrong repair stage")
        else:
            check(expected == meta["repair"]["sha256"], "final repair checkpoint mismatch")
        previous = audit_stage(stage, previous)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run", type=Path)
    audit(parser.parse_args().run)
