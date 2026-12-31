"""Carry a validated joint GR checkpoint across a placement/netlist ECO.

All identities used here are physical pin names or logical parent names. Neither
the DEF instance indices nor the solver's nNN keys survive an OpenDB rewrite.
The previous solution is immutable. Only the new mandatory seed list is edited.
"""
from collections import Counter, defaultdict
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path

from contract import RectIndex, require, validate_grt_source, validate_plan
from f3dgr import capacities, centers
from f3dgr_bonding import _assign, _split
from joint_reuse import input_keys
from odb_adapter import physical_pin_shapes, read_json


_FILES = ("merged_design.json", "adapter.json", "engine/route_plan.json",
          "engine/joint.problem", "engine/joint.routes", "engine/hbt_sharing.json",
          "engine/joint.rc")
_POINT_FILES = ("engine/joint.out.local", "engine/joint.out.points")
_OPTIONAL = (*_POINT_FILES, "engine/routed_design.json")


def _fingerprints(work):
    result = {}
    for name in _FILES + _OPTIONAL:
        path = work / name
        if name in _OPTIONAL and not path.exists():
            continue
        require(path.is_file() and not path.is_symlink() and
                (path.stat().st_size or name in _POINT_FILES),
                f"Missing or invalid incremental artifact: {name}")
        digest = hashlib.sha256()
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        result[name] = digest.hexdigest()
    return result


def seal(work, rc_path=None):
    """Publish a checksum list only after the solver and handoff checks pass."""
    work = Path(work)
    require(rc_path is None or Path(rc_path).resolve() == (work/"engine/joint.rc").resolve(),
            "Unexpected incremental RC path")
    data = dict(version=1, sha256=_fingerprints(work))
    path = work / "engine/incremental.sha256.json"
    with path.open("x") as stream:
        json.dump(data, stream, sort_keys=True)
        stream.write("\n")


def _verify(work):
    path = work / "engine/incremental.sha256.json"
    require(path.is_file() and not path.is_symlink(), "Missing incremental checkpoint seal")
    require(read_json(path) == dict(version=1, sha256=_fingerprints(work)),
            "Stale or incomplete incremental checkpoint")


@dataclass
class Delta:
    active: set
    reserved: list
    demand: dict
    stats: dict
    previous: dict
    routes: dict
    pin_map: dict
    sharing: list
    previous_demand: dict


def _keys(plan):
    """Route keys precede optional borrowing, which renumbers route_index."""
    for parent,keys in input_keys(plan):
        if len(parent["subnets"]) == 3:
            keys = [f"{keys[0]}_{i}" for i in range(3)]
        yield parent, keys


def _routes(path, plan):
    expected = {key for _, keys in _keys(plan) for key in keys}
    result = {}
    with Path(path).open() as stream:
        require(stream.readline().split() == ["PIN3D_ROUTES_V1", str(len(expected))],
                "Inconsistent incremental route count")
        for _ in range(len(expected)):
            name, count = stream.readline().split()
            require(name in expected and name not in result and int(count) >= 0,
                    f"Unexpected or repeated incremental subnet {name}")
            result[name] = [tuple(map(int, stream.readline().split())) for _ in range(int(count))]
        require(not stream.read().strip(), "Unexpected extra route records")
    return result


class _Grid:
    def __init__(self, merged, meta):
        # Imported lazily because the joint driver is also this module's caller.
        from f3dgr_joint import layout
        self.tile, self.edges, self.layers, self.bottom = layout(merged, meta["profile"])
        self.dirs = [merged["layers"][i]["direction"] for i in self.layers]
        self.centers = [centers(axis) for axis in self.edges]
        self.nx, self.ny = map(len, self.centers)
        self.landing = []
        for index in self.layers:
            layer = merged["layers"][index]
            width = layer["width"]
            self.landing.append(max(0.0, layer["min_area"]/width - width))
        self.obs = defaultdict(set)
        for obs in merged["obstacles"]:
            self.obs[obs["layer"]].add(tuple(obs["bounds"]))
        self.merged = merged
        self.unblocked = {}

    def supply(self, level):
        i = self.layers[level]
        return capacities(self.merged["layers"][i], self.edges, self.obs[i])

    def resources(self, parent, keys, routes):
        # Use the union of wire edges and via landings within one parent.
        # No double charge when two branches touch the same metal or when
        # successive cuts in a via stack share their middle landing.
        wires, pads = set(), set()
        for subnet, key in zip(parent["subnets"], keys):
            for l, x, y, m, u, v in routes[key]:
                require(0 <= min(l,m) <= max(l,m) < len(self.layers)
                        and 0 <= min(x,u) <= max(x,u) < self.nx
                        and 0 <= min(y,v) <= max(y,v) < self.ny
                        and int(l >= self.bottom) == subnet["die"] == int(m >= self.bottom)
                        and (l != m) + (x != u) + (y != v) == 1,
                        f"Invalid checkpoint route segment on {key}")
                if l != m:
                    # A local M1/M2-only access has no edge in the GR grid.
                    # Preserve the existing landing model for routed nets.
                    if (max(l, m) == 1 and parent.get("cross_die") is False
                            and len(parent["subnets"]) == 1 and len(routes[key]) == 1):
                        continue
                    pads.update((k,x,y) for k in range(max(1,min(l,m)), max(l,m)+1))
                else:
                    require(l > 0 and self.dirs[l] == int(y != v),
                            f"Wrong checkpoint wire direction on {key}")
                    if x != u:
                        wires.update((l,k,y) for k in range(min(x,u),max(x,u)))
                    else:
                        wires.update((l,x,k) for k in range(min(y,v),max(y,v)))
        demand = dict.fromkeys(wires, 1.0)
        # Match main-new's visitOrdinaryViaLandingShadowByLengths. The joint
        # adapter sets no explicit enclosure length, so use its min_len in DBU.
        for level, x, y in sorted(pads):
            length = self.landing[level]
            if not length:
                continue
            # A blocked edge is unavailable to wires but does not forbid
            # the via. The upstream shadow proxy skips that edge entirely.
            if level not in self.unblocked:
                self.unblocked[level] = bytearray(v > 0 for v in self.supply(level))
            d = self.dirs[level]
            grid = self.centers[d]
            pos = y if d else x
            lo, hi = max(0, pos-1), min(pos+1, len(grid)-1)
            fraction = length / (grid[hi]-grid[lo])
            for edge in range(lo, hi):
                key = (level,x,edge) if d else (level,edge,y)
                if self.unblocked[level][key[1]*self.ny+key[2]]:
                    demand[key] = demand.get(key, 0.0) + fraction
        return demand


def _new_blocks(old, new):
    """Return access keepouts and edges whose available track count shrank."""
    blocks, edges = {}, set()
    for i, boxes in new.obs.items():
        if boxes <= old.obs[i]:
            continue
        layer = new.merged["layers"][i]
        margin = layer["default_spacing"]
        index = blocks[i] = RectIndex(new.tile)
        for xl,xh,yl,yh in boxes - old.obs[i]:
            index.add([xl-margin,xh+margin,yl-margin,yh+margin])
        if i not in new.layers[1:]:
            continue
        level = new.layers.index(i)
        for k,(a,b) in enumerate(zip(old.supply(level),new.supply(level))):
            if b < a:
                edges.add((level,k//new.ny,k%new.ny))
    return blocks, edges


def _pins(merged, meta, net, blocks=None):
    result = {}
    for i, k in net["pins"]:
        ref = meta["pins"][f"{i}:{k}"]
        iterm = ref["kind"] == "iterm"
        inst = ref["inst"] if iterm else ""
        key = (ref["kind"], inst, ref["pin"] if iterm else ref["name"])
        require(key not in result, f"Nonunique pin on {net['name']}")
        # Exported cell shape coordinates are already transformed into DBU.
        # A cell can move or resize within a GCell without changing its AP.
        shapes = tuple((s["layer"],tuple(s["bounds"])) for s in physical_pin_shapes(merged, (i,k)))
        if blocks and any(l in blocks and next(blocks[l].overlapping(box),None)
                          for l,box in shapes):
            return None
        cell = merged["instances"][i]
        signature = (ref["die"], ref["driver"], meta["instances"][inst]["master"] if iterm else "",
                     cell.get("position"), cell.get("orientation"), shapes)
        result[key] = ((i,k), signature)
    return result


def _bond_id(parent, slot=0):
    bond, = [i for i,k in parent["subnets"][slot]["pins"] if k == -1]
    return bond


def _seeds(merged, meta, plan, planned, previous, frozen, active):
    legal = {(s["x"],s["y"]):s for s in meta["sites"] if not s["blocked"]}
    required = [p for p in plan["parents"] if p["cross_die"]]
    # Optional borrowing must never starve a mandatory crossing created by
    # the ECO. Release whole borrowed parents, never just one of their bonds.
    for name in sorted(frozen):
        if len(legal) - 2*len(frozen) >= len(required):
            break
        active.add(name)
        del frozen[name]
    reserved = [xy for points in frozen.values() for xy in points]
    for point in reserved:
        del legal[point]
    selected = {}
    for p in required:
        xy = previous.get(p["name"])
        if xy in legal:
            selected[p["index"]] = legal.pop(xy)
        else:
            require(p["name"] in active, f"Lost retained HBT for {p['name']}")
    requests = []
    for p in required:
        if p["index"] in selected:
            continue
        _, (a,b) = _split(merged, merged["nets"][p["index"]])
        xs, ys = sorted(a[:2]+b[:2]), sorted(a[2:]+b[2:])
        requests.append((xs[2]-xs[1]+ys[2]-ys[1], p["index"], xs, ys))
    if requests:
        rows = defaultdict(dict)
        for (x,y),site in legal.items():
            rows[x][y] = site
        selected.update(_assign(rows, requests))
    xl,xh,yl,yh = merged["terminal_shape_template"]
    for p in required:
        site = selected[p["index"]]
        x,y = site["x"],site["y"]
        tid = _bond_id(p)
        bounds = [x+xl,x+xh,y+yl,y+yh]
        plan["terminals"][tid].update(position=[x,y], bounds=bounds, site_id=site["id"])
        planned["terminals"][tid].update(position=[x,y])
        planned["terminals"][tid]["port"]["bounds"] = bounds
    validate_plan(meta, merged, plan, planned)
    return reserved


def prepare(prev_work, merged, meta, plan, planned, *, expand=()):
    """Restore compatible sites and reserve only the unchanged routing demand."""
    work = Path(prev_work)
    _verify(work)
    old = read_json(work/"merged_design.json")
    prev_meta = read_json(work/"adapter.json")
    previous = read_json(work/"engine/route_plan.json")
    sharing = read_json(work/"engine/hbt_sharing.json")
    validate_grt_source(previous, "f3dgr")
    validate_plan(prev_meta, old, previous, dict(layers=old["layers"], terminals=previous["terminals"]))
    validate_plan(meta, merged, plan, planned)
    for a,b,fields in ((old,merged,("dbu","boundary","die_region","layers","terminal_shape_template")),
                       (prev_meta,meta,("profile","via_boxes","stack_landing_pads"))):
        for field in fields:
            require(a.get(field) == b.get(field), f"Incompatible incremental checkpoint: {field}")
    require({(s["x"],s["y"]) for s in meta["sites"]} ==
            {(s["x"],s["y"]) for s in prev_meta["sites"]}, "Incompatible HBT lattice")
    grid = _Grid(merged,meta)
    blocks, reduced = _new_blocks(_Grid(old,prev_meta),grid)
    routes = _routes(work/"engine/joint.routes", previous)
    current = {n["name"]:n for n in merged["nets"]}
    before = {n["name"]:n for n in old["nets"]}
    require(len(current) == len(merged["nets"]) and len(before) == len(old["nets"]),
            "Nonunique incremental parent names")
    active = set(expand)
    require(active <= current.keys(), "Unknown expansion parent")
    added = current.keys() - before.keys()
    active.update(added)
    matched = {}
    changed = set()
    for name,net in current.items():
        if name in added:
            continue
        if (prev_meta["net_properties"][name] != meta["net_properties"][name]
                or before[name]["terminal_removed"] != net["terminal_removed"]):
            changed.add(name)
            continue
        a = _pins(old,prev_meta,before[name])
        b = _pins(merged,meta,net,blocks)
        if b is None or a.keys()!=b.keys() or any(a[key][1]!=b[key][1] for key in a):
            changed.add(name)
        else:
            matched[name] = [(a[key][0],b[key][0]) for key in a]
    active.update(changed)
    legal = {(s["x"],s["y"]) for s in meta["sites"] if not s["blocked"]}
    terms = {t["id"]:tuple(t["position"]) for t in previous["terminals"]}
    borrowed = {s["parent"]:s for s in sharing}
    require(len(borrowed)==len(sharing) and
            borrowed.keys()=={p["name"] for p in previous["parents"] if len(p["subnets"]) == 3},
            "Inconsistent borrowing parent set")
    prior_demand = Counter()
    mandatory, frozen = {}, {}
    for parent,keys in _keys(previous):
        name = parent["name"]
        footprint = grid.resources(parent, keys, routes)
        prior_demand.update(footprint)
        if name not in current:
            continue
        if reduced and not reduced.isdisjoint(footprint):
            active.add(name)
        if parent["cross_die"]:
            xy = mandatory[name] = terms[_bond_id(parent)]
            if xy not in legal:
                active.add(name)
        elif len(keys) == 3:
            record = borrowed.get(name)
            ids = [_bond_id(parent,k) for k in (0,2)]
            require(record and record["key"] == keys[0][:-2] and record["terminals"] == ids,
                    f"Sharing identity changed on {name}")
            points = [terms[i] for i in ids]
            if not legal.issuperset(points):
                active.add(name)
            if name not in active:
                frozen[name] = points
    reserved = _seeds(merged, meta, plan, planned, mandatory, frozen, active)
    pin_map = {a:b for n in matched.keys()-active for a,b in matched[n]}
    # Use a second pass for active routes only. Their old demand, including
    # removed parents, must be entirely absent from the remaining grid.
    demand = prior_demand.copy()
    for parent,keys in _keys(previous):
        if parent["name"] in active or parent["name"] not in current:
            demand.subtract(grid.resources(parent,keys,routes))
    demand = {key:value for key,value in demand.items() if value>1e-10}
    stats = dict(previous_parents=len(before), current_parents=len(current),
                 deleted=len(before.keys()-current.keys()), added=len(added), changed=len(changed),
                 rerouted=len(active), retained=len(current)-len(active),
                 retained_sharing=len(frozen), retained_mandatory=sum(
                     p["cross_die"] and p["name"] not in active for p in plan["parents"]),
                 reserved_edges=len(demand), reduced_edges=len(reduced))
    return Delta(active,reserved,demand,stats,previous,routes,pin_map,sharing,prior_demand)


def overflow_neighbors(delta, merged, meta, plan, routes_path):
    """Release neighbours only on new or worsened contention with active nets."""
    if not delta.active:
        return set()
    grid = _Grid(merged,meta)
    routes = _routes(routes_path,plan)
    rerouted = Counter()
    for parent,keys in _keys(plan):
        if parent["name"] in delta.active:
            rerouted.update(grid.resources(parent,keys,routes))
    conflicts = set()
    levels = {k[0] for k in rerouted if k in delta.demand}
    for level in levels:
        for index,capacity in enumerate(grid.supply(level)):
            key = (level,index//grid.ny,index%grid.ny)
            if key in delta.demand and key in rerouted:
                now = rerouted[key]+delta.demand[key]
                if now > max(capacity,delta.previous_demand.get(key,0))+1e-9:
                    conflicts.add(key)
    if not conflicts:
        return set()
    return {p["name"] for p,keys in _keys(plan) if p["name"] not in delta.active
            and not conflicts.isdisjoint(grid.resources(p,keys,routes))}
