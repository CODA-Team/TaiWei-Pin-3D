"""Pin3D's fixed-bond interface to the F3DGR embedded global router.

GCells are die-local. Only integer DBU coordinates, never GCell indices,
cross the bond. Layer zero is the die's cell pin layer, including on Top.
"""
from bisect import bisect_left, bisect_right
from collections import defaultdict
import json

from contract import require, validate_plan
from odb_adapter import die_grid_profile, drt_grid_pitch, physical_pin_shapes, read_json


def layer_map(merged, profile, die):
    boundary = merged["boundary"]
    if die == 0:
        return list(range(boundary - len(profile.get("bottom_access_stack", []))))
    return list(range(len(merged["layers"]) - 1, boundary, -1))


def grids(merged, profile, die):
    pitch = drt_grid_pitch(merged, die_grid_profile(profile, die))
    xl, xh, yl, yh = merged["die_region"]
    edges = [list(range(lo, hi, pitch)) + [hi] for lo, hi in ((xl, xh), (yl, yh))]
    require(all(len(e) >= 3 for e in edges), "F3DGR needs at least two GCells on each axis")
    return edges


def centers(edges):
    return [(a + b) // 2 for a, b in zip(edges, edges[1:])]


def capacities(layer, edges, obstacles):
    """Count real unblocked tracks between adjacent cell centers.

    A track blocked by several overlapping OBS/PG shapes is charged once.
    Each bit represents one physical track, including nonuniform track lists.
    """
    direction = layer["direction"]
    parallel, perpendicular = edges[direction], edges[1 - direction]
    along = centers(parallel)
    tracks = layer.get("track_coordinates") or range(
        layer["first_track"], layer["last_track"] + 1, layer["pitch"])
    offsets = [bisect_left(tracks, v) for v in perpendicular]
    counts = [b - a for a, b in zip(offsets, offsets[1:])]
    blocks = defaultdict(int)
    halo = layer["default_spacing"] + (layer["width"] + 1) // 2
    for box in obstacles:
        a, b, lo, hi = box if direction == 0 else box[2:] + box[:2]
        begin = max(0, bisect_right(along, a - halo) - 1)
        end = min(len(along) - 1, bisect_left(along, b + halo))
        first = bisect_right(tracks, lo - halo)
        last = bisect_left(tracks, hi + halo)
        if first >= last or begin >= end:
            continue
        row = max(0, bisect_right(offsets, first) - 1)
        while row < len(counts) and offsets[row] < last:
            l = max(first, offsets[row]) - offsets[row]
            h = min(last, offsets[row + 1]) - offsets[row]
            if h > l:
                mask = ((1 << (h - l)) - 1) << l
                for col in range(begin, end):
                    blocks[col, row] |= mask
            row += 1
    for x in range(len(edges[0]) - 1):
        for y in range(len(edges[1]) - 1):
            col, row = (x, y) if direction == 0 else (y, x)
            mask = blocks.get((col, row), 0)
            yield 0 if col == len(along) - 1 else counts[row] - bin(mask).count("1")


def access_points(merged, layers, edges, terminals, pin):
    def cell(axis, value):
        e = edges[axis]
        require(e[0] <= value <= e[-1], f"Pin outside die at {value}")
        return min(len(e)-2, bisect_right(e, value) - 1)

    if pin[1] == -1:
        x, y = terminals[pin[0]]["position"]
        return [(len(layers) - 1, cell(0, x), cell(1, y))]
    # The GRT anchor is a GCell on the pin geometry. TritonRoute computes
    # exact on-track APs on the original pin rectangles during pin_access.
    result = {}
    for shape in physical_pin_shapes(merged, pin):
        index = layers.index(shape["layer"])
        xl, xh, yl, yh = shape["bounds"]
        x, y = cell(0, (xl + xh) // 2), cell(1, (yl + yh) // 2)
        result.setdefault((index, x, y), None)
    require(result, f"No pin geometry for {pin}")
    return list(result)


def write_problem(path, merged, meta, plan, die):
    profile = meta["profile"]
    layers = layer_map(merged, profile, die)
    edges = grids(merged, profile, die)
    nx, ny = (len(e) - 1 for e in edges)
    terms = {t["id"]: t for t in plan["terminals"]}
    by_layer = defaultdict(list)
    for obs in merged["obstacles"]:
        by_layer[obs["layer"]].append(obs["bounds"])
    subnets = [sub for parent in plan["parents"] for sub in parent["subnets"] if sub["die"] == die]
    dbu = merged["dbu"]
    def driver(p):
        return p[1] != -1 and meta["pins"][f"{p[0]}:{p[1]}"]["driver"]

    pins_by_net = {}
    with path.open("x") as stream:
        print("PIN3D_F3DGR_V1", dbu, nx, ny, len(layers), len(subnets), file=stream)
        for axis in edges:
            c = centers(axis)
            print(*(b-a for a, b in zip(c, c[1:])), file=stream)
        for level, idx in enumerate(layers):
            layer = merged["layers"][idx]
            width = layer["width"]
            min_len = max(0.0, (layer["min_area"] / width - width) / dbu)
            print(layer["name"], layer["direction"], width, layer["default_spacing"], min_len,
                  layer["resistance_per_square"], layer["capacitance_per_square_distance"], file=stream)
            capacity = capacities(layer, edges, by_layer[idx]) if level else [0] * (nx*ny)
            print(" ".join(map(str, capacity)), file=stream)
        for index, sub in enumerate(subnets):
            name = f"n{index}"
            ordered = sorted(sub["pins"], key=lambda pin: 0 if driver(pin) else (1 if pin[1] == -1 else 2))
            aps = [access_points(merged, layers, edges, terms, pin) for pin in ordered]
            pins_by_net[name] = (sub, aps)
            print(name, len(aps), file=stream)
            for points in aps:
                print(len(points), *(v for point in points for v in point), file=stream)
    return layers, edges, pins_by_net


def check_tree(name, pins, neighbors):
    """Each terminal needs a reachable access point on one connected tree."""
    todo = [next(iter(neighbors))]
    seen = set()
    while todo:
        point = todo.pop()
        if point not in seen:
            seen.add(point)
            todo.extend(neighbors[point])
    require(len(seen) == len(neighbors), f"Disconnected F3DGR tree on {name}")
    require(all(any(ap in seen for ap in pin) for pin in pins),
            f"F3DGR tree does not reach every pin on {name}")


def read_routes(path, layers, edges, nets, directions=None, *, local_anchors=None, local_points=None):
    """Reject partial / foreign routes. Local nets need only their via stack."""
    stats = dict(subnets=len(nets), segments=0, local_stacks=0)
    nx, ny = (len(e) - 1 for e in edges)
    seen = set()
    anchors = dict(local_anchors or {})
    points = dict(local_points or {})
    stats["same_layer_points"] = len(points)
    with path.open() as stream:
        require(stream.readline().split() == ["PIN3D_ROUTES_V1", str(len(nets))],
                "Wrong F3DGR result header or subnet count")
        for _ in range(len(nets)):
            name, count = stream.readline().split()
            require(name in nets and name not in seen, f"Invalid or repeated F3DGR subnet {name}")
            seen.add(name)
            sub, aps = nets[name]
            boxes = set()
            neighbors = defaultdict(list)
            count = int(count)
            require(count >= 0, "Negative segment count")
            stats["segments"] += count
            for _ in range(count):
                l, x, y, m, u, v = map(int, stream.readline().split())
                require((l != m) + (x != u) + (y != v) == 1 and
                        0 <= min(l,m) <= max(l,m) < len(layers) and
                        0 <= min(x,u) <= max(x,u) < nx and 0 <= min(y,v) <= max(y,v) < ny,
                        f"Invalid F3DGR segment on {sub['name']}")
                if l == m and directions is not None:
                    require(l > 0 and directions[l] == int(y != v),
                            f"Wrong F3DGR metal direction on {sub['name']}")
                start, end = sorted(((l,x,y), (m,u,v)))
                axis = 0 if l != m else (1 if x != u else 2)
                # A branch can meet an interior GCell of a compressed run.
                last = start
                for k in range(start[axis] + 1, end[axis] + 1):
                    point = start[:axis] + (k,) + start[axis+1:]
                    neighbors[last].append(point)
                    neighbors[point].append(last)
                    last = point
                for level in range(min(l,m), max(l,m)+1):
                    boxes.add((level, min(x,u), max(x,u), min(y,v), max(y,v)))
            if boxes:
                check_tree(sub["name"], aps, neighbors)
            elif name in points:
                # A point consumes no global edge. Use the actual engine AP
                # even if several GCells are common to all the terminals.
                point = points.pop(name)
                l, x, y = point
                require(0 <= l < len(layers) and 0 <= x < nx and 0 <= y < ny
                        and all(point in pin for pin in aps)
                        and all(k != -1 for _, k in sub["pins"]),
                        f"Invalid same-layer local point on {name}")
                sub["local_point"] = list(point)
                boxes.update((level, x, x, y, y) for level in range(l, max(1, l)+1))
                stats["local_stacks"] += 1
            elif name in anchors:
                # Both terminals already expose this M1 point. Preserve the
                # selected GCell even when another common cell sorts first.
                point = anchors.pop(name)
                l, x, y = point
                require(l == 0 and 0 <= x < nx and 0 <= y < ny and
                        sub["die"] == 0 and len(aps) == 2 and all(point in pin for pin in aps),
                        f"Invalid local access point on {name}")
                boxes.update((level, x, x, y, y) for level in (0, 1))
                stats["local_stacks"] += 1
            else:
                require(local_points is None or any(k == -1 for _, k in sub["pins"]),
                        f"Missing same-layer local point on {name}")
                common = set.intersection(*({(x, y) for _, x, y in pin} for pin in aps))
                require(common, f"Unrouted nonlocal subnet {sub['name']}")
                x, y = min(common)
                levels = [next(l for l, u, v in pin if (u,v) == (x,y)) for pin in aps]
                for level in range(min(levels), max(1, max(levels)) + 1):
                    boxes.add((level, x, x, y, y))
                stats["local_stacks"] += 1
            sub["guides"] = [
                {"layer": layers[level], "bounds": [edges[0][xl], edges[0][xh+1],
                                                     edges[1][yl], edges[1][yh+1]]}
                for level, xl, xh, yl, yh in sorted(boxes)]
        require(not stream.read().strip(), "Unexpected extra F3DGR output")
        require(not anchors and not points, "Unmatched local access points in F3DGR output")
    return stats


def route_f3dgr(run, exe, flute, threads):
    from f3dgr_bonding import make_plan
    work = run.work
    target = work / "engine"
    target.mkdir()
    merged, meta = read_json(work / "merged_design.json"), read_json(work / "adapter.json")
    plan, planned = make_plan(merged, meta["sites"])
    owners = validate_plan(meta, merged, plan, planned)
    require(len(owners) == sum(n["terminal_removed"] for n in merged["nets"]),
            "Expected one HBT per mixed net")
    stats = {"hbt_count": len(owners), "metal_sharing": False, "dies": {}}
    # The reader also verifies the coordinates against the physical DEF.
    run.metadata["planning"] = stats
    for die, label in enumerate(("bottom", "top")):
        source = target / f"{label}.problem"
        result = target / f"{label}.routes"
        layers, edges, nets = write_problem(source, merged, meta, plan, die)
        run.command("f3dgr-" + label, [exe, source, result, flute, threads])
        counts = read_routes(result, layers, edges, nets,
                            [merged["layers"][i]["direction"] for i in layers])
        stats["dies"][label] = dict(counts, layers=[merged["layers"][i]["name"] for i in layers],
                                     grid=[len(e) - 1 for e in edges])
    plan.update(engine="f3dgr", operation="route", routing_performed=True)
    for name, data in (("route_plan", plan), ("routed_design", planned), ("f3dgr_summary", stats)):
        with (target / f"{name}.json").open("x") as out:
            json.dump(data, out, separators=(",", ":"))
