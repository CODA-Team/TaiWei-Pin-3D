"""Seed mandatory HBT subnets for F3DGR from the Pin3D ODB export.

The ODB exporter owns technology checks (including access vias and PG keepouts).
Only unblocked, explicitly enumerated coordinates can be consumed here.  Each
mixed parent gets one through connection. Optional borrowing is chosen later
by joint GR and materialized in f3dgr_sharing.py.
"""

from contract import require


def _tracks(layer):
    exact = layer.get("track_coordinates")
    if exact:
        return set(exact)
    return range(layer["first_track"], layer["last_track"] + 1, layer["pitch"])


def _catalog(merged, sites):
    boundary = merged["boundary"]
    layers = merged["layers"]
    require(0 < boundary < len(layers) - 1, "Missing HBT interface layers")
    tracks = {layer["direction"]: _tracks(layer)
              for layer in (layers[boundary - 1], layers[boundary + 1])}
    require(set(tracks) == {0, 1}, "HBT landing layers need orthogonal tracks")
    xl, xh, yl, yh = merged["die_region"]
    dxl, dxh, dyl, dyh = merged["terminal_shape_template"]
    require(dxl < dxh and dyl < dyh, "Invalid HBT cut shape")
    ids, coordinates = set(), set()
    rows = {}
    for site in sites:
        x, y, key = site["x"], site["y"], str(site["id"])
        require(type(x) is int and type(y) is int, "HBT coordinates must be integer DBU")
        require(key not in ids and (x, y) not in coordinates, "Duplicate HBT site ID or position")
        coordinates.add((x, y))
        ids.add(key)
        if site.get("blocked", False):
            continue
        # The export's direction is 1 for vertical, i.e. the preferred X track.
        require(x in tracks[1] and y in tracks[0], f"HBT site {key} is off track")
        require(xl <= x + dxl and x + dxh <= xh and yl <= y + dyl and y + dyh <= yh,
                f"HBT site {key} extends outside the die")
        rows.setdefault(x, {})[y] = site
    return rows


def _split(merged, net):
    """Group original pin references and estimate their physical bounding boxes."""
    boundary = merged["boundary"]
    by_die = [[], []]
    boxes = [None, None]
    for pin in net["pins"]:
        instance, index = pin
        require(0 <= instance < len(merged["instances"]) and index >= 0,
                f"Invalid original pin on {net['name']}")
        cell = merged["instances"][instance]
        shapes = merged["macros"][cell["macro"]]["pins"][index]
        require(shapes, f"Missing pin geometry on {net['name']}")
        die = int(shapes[0]["layer"] > boundary)
        for shape in shapes:
            layer = shape["layer"]
            require(0 <= layer < len(merged["layers"]) and layer != boundary
                    and int(layer > boundary) == die,
                    f"Invalid or cross-die pin shape on {net['name']}")
        by_die[die].append(pin)
        if net["terminal_removed"]:
            # The ODB exporter stores absolute DBU boxes, not master-local shapes.
            # The estimate affects site ranking only. Preserve all real pin shapes.
            for shape in shapes:
                xl, xh, yl, yh = shape["bounds"]
                x, y = (xl + xh) // 2, (yl + yh) // 2
                old = boxes[die]
                boxes[die] = ([min(x, old[0]), max(x, old[1]), min(y, old[2]), max(y, old[3])]
                              if old else [x, x, y, y])
    require(any(by_die) and all(by_die) == net["terminal_removed"],
            f"Physical pins disagree with cross-die flag on {net['name']}")
    return by_die, boxes


def _axis_cost(coord, limits):
    """Additional sum of per-die HPWL and a deterministic center tie-breaker."""
    a, b, c, d = limits
    # For a fixed pair of die intervals their total distance to coord is
    # minimized everywhere in [b, c]. The constant baseline can be dropped.
    return (max(0, a - coord, coord - d) + max(0, b - coord, coord - c),
            abs(2 * coord - b - c), coord)


def _assign(rows, requests):
    """Give narrow optimal regions first choice, minimizing HPWL per choice."""
    capacity = sum(len(row) for row in rows.values())
    require(len(requests) <= capacity,
            f"Insufficient HBT sites: {len(requests)} mixed nets, {capacity} legal sites")
    ys = {y for row in rows.values() for y in row}
    result = {}
    for _, index, xs_box, ys_box in sorted(requests):
        # Additive X/Y costs let us compare only the best legal Y per X.
        # This also handles holes, nonuniform pitch and occupied coordinates.
        y_order = sorted(_axis_cost(y, ys_box) for y in ys)
        best = None
        for x, row in rows.items():
            cx, tx, _ = _axis_cost(x, xs_box)
            for cy, ty, y in y_order:
                if y in row:
                    score = (cx + cy, tx + ty, x, y)
                    if best is None or score < best:
                        best = score
                    break
        _, _, x, y = best
        result[index] = rows[x].pop(y)
        if not rows[x]:
            del rows[x]
    return result


def make_plan(merged, sites):
    """Return (route_plan, planned_design) with unmodified physical layer indices.

    A terminal's port in planned_design is the virtual HBT cut. The routing
    adapter must expose the corresponding physical landing metal on each die,
    applying any platform-specific fixed access stack before global routing.
    """
    require(not any(merged.get(key) for key in ("terminals", "terminal_count", "subnet_pins", "subnet_dies")),
            "Expected a merged design before HBT splitting")
    rows = _catalog(merged, sites["sites"] if isinstance(sites, dict) else sites)
    plan = {"schema_version": 1, "dbu": merged["dbu"], "boundary": merged["boundary"],
            "operation": "plan", "routing_performed": False, "cost_model": "fixed_hbt_hpwl",
            "parents": [], "terminals": []}
    planned = dict(merged, terminals=[], subnet_pins=[], subnet_dies=[])
    requests = []
    route_index = 0
    for index, net in enumerate(merged["nets"]):
        require(index == net["index"], "Nonconsecutive net index")
        groups, boxes = _split(merged, net)
        if net["terminal_removed"]:
            bottom, top = boxes
            xs, ys = sorted(bottom[:2] + top[:2]), sorted(bottom[2:] + top[2:])
            width = (xs[2] - xs[1]) + (ys[2] - ys[1])
            requests.append((width, index, xs, ys))
        subnets = []
        for die, pins in enumerate(groups):
            if pins:
                subnets.append({"index": len(subnets), "route_index": route_index, "die": die,
                                "name": net["name"], "pins": pins, "guides": [], "segments": []})
                route_index += 1
        plan["parents"].append({"index": index, "name": net["name"],
                                "cross_die": net["terminal_removed"], "subnets": subnets})
        planned["subnet_pins"].append([s["pins"] for s in subnets])
        planned["subnet_dies"].append([s["die"] for s in subnets])

    dxl, dxh, dyl, dyh = merged["terminal_shape_template"]
    for tid, (index, site) in enumerate(sorted(_assign(rows, requests).items())):
        x, y = site["x"], site["y"]
        bounds = [x + dxl, x + dxh, y + dyl, y + dyh]
        plan["terminals"].append({"id": tid, "name": f"T{tid}", "site_id": site["id"],
                                  "position": [x, y], "bounds": bounds})
        planned["terminals"].append({"index": tid, "kind": 1, "name": f"T{tid}",
                                     "position": [x, y], "port": {"layer": merged["boundary"],
                                                                   "bounds": bounds}})
        for subnet in plan["parents"][index]["subnets"]:
            subnet["pins"].append([tid, -1])
    return plan, planned
