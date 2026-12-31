"""Materialize F3DGR's two-crossing borrow paths as fixed, die-local nets."""
from contract import require, validate_plan


def available_portals(meta, plan, edges):
    """Match pin3dPortals() after simultaneous mandatory HBT relocation."""
    occupied = {tuple(t["position"]) for t in plan["terminals"]}
    tile = edges[0][1] - edges[0][0]
    result = {}
    for site in meta["sites"]:
        xy = site["x"], site["y"]
        if site["blocked"] or xy in occupied:
            continue
        cell = tuple((pos - axis[0]) // tile for pos, axis in zip(xy, edges))
        require(all(axis[0] <= pos < axis[-1] for pos, axis in zip(xy, edges)),
                "HBT outside the joint grid")
        previous = result.get(cell)
        if previous is None or xy < (previous["x"], previous["y"]):
            result[cell] = site
    return result


def add_terminal(merged, plan, planned, site):
    tid = len(plan["terminals"])
    name = f"T{tid}"
    x, y = site["x"], site["y"]
    xl, xh, yl, yh = merged["terminal_shape_template"]
    box = [x+xl, x+xh, y+yl, y+yh]
    plan["terminals"].append(dict(id=tid, name=name, site_id=site["id"],
                                  position=[x, y], bounds=box))
    planned["terminals"].append(dict(index=tid, kind=1, name=name, position=[x, y],
                                     port=dict(layer=merged["boundary"], bounds=box)))
    return [tid, -1]


def commit_sharing(stream, merged, meta, plan, planned, nets, edges, *, retained=None):
    """Rebuild the three components without changing the logical parent or STA.

    Input keys refer to the original joint problem. Only the two home
    components have real terminals. The other die has one HBT-to-HBT net.
    """
    header = stream.readline().split()
    require(len(header) == 2 and header[0] == "PIN3D_SHARING_V1",
            "Missing joint sharing result. Rebuild the Pin3D joint binary")
    count = int(header[1])
    plan.update(engine="f3dgr", metal_sharing=True)
    require(0 <= count <= len(plan["parents"]), "Invalid metal sharing count")
    eligible = {"n"+str(p["subnets"][0]["route_index"]): p for p in plan["parents"]
                if not p["cross_die"] and len(p["subnets"]) == 1}
    portals = available_portals(meta, plan, edges) if count else {}
    # Replaying the old bridge uses the exact physical site. A different
    # released mandatory HBT can change the first free site in its GCell.
    retained = retained or {}
    sites = {(s["x"], s["y"]): s for s in meta["sites"] if not s["blocked"]} if retained else {}
    used = {p["name"] for p in plan["parents"]}
    records = []
    for _ in range(count):
        key, x0, y0, x1, y1 = stream.readline().split()
        parent = eligible.pop(key, None)
        require(parent is not None and nets.get(key) is parent["subnets"][0],
                f"Unknown, repeated or mixed borrowing net {key}")
        old = nets.pop(key)
        pins, home = old["pins"], old["die"]
        cells = [(int(x0), int(y0)), (int(x1), int(y1))]
        ends = []
        for i, cell in enumerate(cells):
            site = portals.pop(cell, None)
            if key in retained:
                xy = retained[key][i]
                tile = edges[0][1] - edges[0][0]
                require(site is not None and xy in sites and
                        tuple((pos-axis[0])//tile for pos, axis in zip(xy, edges)) == cell,
                        "Invalid reserved portal on " + key)
                site = sites[xy]
            require(site is not None, f"Blocked, repeated or invalid sharing portal {cell}")
            ends.append(add_terminal(merged, plan, planned, site))
        groups = []
        for _side in range(2):
            size, *indices = map(int, stream.readline().split())
            require(size == len(indices) and size > 0, f"Empty or malformed terminal list on {key}")
            groups.append(indices)
        require(sorted(groups[0]+groups[1]) == list(range(len(pins))),
                f"Lost or repeated original pin on {key}")
        source, sinks = ([pins[k] for k in group] for group in groups)
        require(sum(meta["pins"][f"{i}:{j}"]["driver"] for i, j in source) == 1
                and not any(meta["pins"][f"{i}:{j}"]["driver"] for i, j in sinks),
                f"Borrowed net driver is not on the source segment of {key}")
        components = []
        for role, members in enumerate((source+[ends[0]], ends, sinks+[ends[1]])):
            name = f"__PIN3D_SHARE_{parent['index']}_{role}"
            while name in used:
                name += "_"
            used.add(name)
            sub = dict(index=role, name=name, die=1-home if role == 1 else home,
                       pins=members, guides=[], segments=[])
            components.append(sub)
            nets[f"{key}_{role}"] = sub
        parent["subnets"] = components
        planned["subnet_pins"][parent["index"]] = [s["pins"] for s in components]
        planned["subnet_dies"][parent["index"]] = [s["die"] for s in components]
        records.append(dict(key=key, parent=parent["name"], home=home, cells=cells,
                            terminals=[pin[0] for pin in ends]))
    for idx, sub in enumerate(s for p in plan["parents"] for s in p["subnets"]):
        sub["route_index"] = idx
    validate_plan(meta, merged, plan, planned)
    return records
