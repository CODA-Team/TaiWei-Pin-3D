"""Pure geometry and transfer-contract checks for the F3DGR adapter.

Coordinates in the private contract use database units. F3DGR rectangles use
``[xmin, xmax, ymin, ymax]``; DEF and OpenDB use ``(xmin, ymin, xmax, ymax)``.
"""
from bisect import bisect_right
from collections import Counter, defaultdict


class ContractError(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise ContractError(message)


def bounds(rect):
    return [rect.xMin(), rect.xMax(), rect.yMin(), rect.yMax()]


def intersects(a, b, spacing=0):
    return (a[0] < b[1] + spacing and b[0] < a[1] + spacing
            and a[2] < b[3] + spacing and b[2] < a[3] + spacing)


def transform_box(box, orientation, origin):
    matrices = {"R0": (1,0,0,1), "R90": (0,-1,1,0), "R180": (-1,0,0,-1),
                "R270": (0,1,-1,0), "MX": (1,0,0,-1), "MY": (-1,0,0,1),
                "MXR90": (0,1,1,0), "MYR90": (0,-1,-1,0)}
    require(orientation in matrices, f"Unsupported instance orientation {orientation}")
    a,b,c,d = matrices[orientation]
    points = [(a*x+b*y+origin[0],c*x+d*y+origin[1])
              for x in (box[0],box[1]) for y in (box[2],box[3])]
    return [min(x for x,y in points),max(x for x,y in points),
            min(y for x,y in points),max(y for x,y in points)]


def grid_for_sites(values, low, high):
    """One GCell per physical site coordinate; never coalesce aliases."""
    values = sorted(set(values))
    require(values and low < values[0] <= values[-1] < high,
            "HBT site coordinates must lie strictly inside the die")
    edges = [low] + [(a + b) // 2 for a, b in zip(values, values[1:])] + [high]
    require(all(a < b for a, b in zip(edges, edges[1:])), "Degenerate HBT GCell grid")
    cells = [bisect_right(edges, x) - 1 for x in values]
    require(len(set(cells)) == len(values), "Multiple HBT coordinates alias one GCell")
    return edges


def thin_tracks(tracks, minimum_pitch):
    """Keep a deterministic legal subset of real tracks, including nonuniform grids."""
    result = []
    for value in sorted(set(tracks)):
        if not result or value - result[-1] >= minimum_pitch:
            result.append(value)
    return result


def required_site_pitch(via_boxes, spacings):
    return [max(box[1] - box[0] + spacings[name] for name, box in via_boxes),
            max(box[3] - box[2] + spacings[name] for name, box in via_boxes)]


def track_model(tracks, nominal_pitch):
    """Keep exact nonuniform tracks; never synthesize absent routing tracks."""
    require(len(tracks) >= 2 and all(a < b for a,b in zip(tracks,tracks[1:])),
            "Track coordinates must be strictly increasing")
    pitch = tracks[1]-tracks[0]
    uniform = all(b-a == pitch for a,b in zip(tracks,tracks[1:]))
    if not uniform:
        require(nominal_pitch > 0, "Nonuniform tracks need a positive nominal technology pitch")
        pitch = nominal_pitch
    result = {"first_track":tracks[0],"last_track":tracks[-1],"pitch":pitch,"track_count":len(tracks)}
    if not uniform:
        result["track_coordinates"] = list(tracks)
    return result


class RectIndex:
    """Small spatial index used for HBT landing keepouts and connectivity."""
    def __init__(self, pitch):
        self.pitch = max(1, int(pitch))
        self.cells = defaultdict(list)

    def keys(self, box):
        for x in range(box[0] // self.pitch, box[1] // self.pitch + 1):
            for y in range(box[2] // self.pitch, box[3] // self.pitch + 1):
                yield x, y

    def add(self, box, value=None):
        for key in self.keys(box):
            self.cells[key].append((box, value))

    def overlapping(self, box):
        seen = set()
        for key in self.keys(box):
            for other, value in self.cells.get(key, ()):
                marker = id(other)
                if marker not in seen and intersects(box, other):
                    seen.add(marker)
                    yield other, value


def _validate_subnet_tree(parent, ends, real_dies, mixed, sharing):
    """Edges are physical HBTs. A borrowing route goes home -> away -> home."""
    name, subnets = parent["name"], parent["subnets"]
    require(real_dies and mixed == (len(real_dies) == 2) and parent.get("cross_die", mixed) == mixed,
            f"Cross-die classification changed for {name}")
    require(all(set(pair) == {0, 1} for pair in ends.values()),
            f"HBT must connect both dies for {name}")
    if not ends:
        require(not mixed and len(subnets) == 1, f"Disconnected subnets for {name}")
        return
    if not mixed:
        require(sharing, f"Unexpected metal sharing for {name}")
        # The upstream excursion has exactly two distinct home fragments and
        # one bridge containing only the opposite pins of the two bonds.
        home, = real_dies
        require(len(ends) == 2 and len(subnets) == 3
                and len({pair[home] for pair in ends.values()}) == 2
                and len({pair[1 - home] for pair in ends.values()}) == 1
                and all(len(s["pins"]) >= 2 for s in subnets),
                f"Invalid two-HBT metal sharing topology for {name}")
        return
    # Mixed parents have one mandatory bond between their two subnets.
    require(len(ends) == 1, f"Extra HBT on mixed F3DGR net {name}")
    require(len(subnets) == 2, f"Expected two subnets for mixed net {name}")


def uses_direct_m10(profile):
    """Identify both direct mixed interfaces, excluding RDL and fixed stacks."""
    return profile.get("direct_hbt_xy", False) or (
        profile.get("bottom_layers", [])[-1:] == ["M10"]
        and profile.get("top_layers", [])[:1] == ["M6_m"]
        and not profile.get("bottom_access_stack"))


def check_direct_hbts(metadata, plan):
    """Check actual selected cuts and pads independently of the planner mask."""
    if not uses_direct_m10(metadata.get("profile", {})):
        return
    require(metadata["dbu"] == 1000, "Expected nm coordinates for direct HBTs")
    columns = defaultdict(list)
    for terminal in plan["terminals"]:
        x, y = terminal["position"]
        columns[x].append(y)
    xs = sorted(columns)
    require(all(b - a >= 1600 for a, b in zip(xs, xs[1:])),
            "Direct HBTs must use M10 columns at least 1600 nm apart")
    for x, values in columns.items():
        ys = sorted(values)
        for lo, hi in zip(ys, ys[1:]):
            require(hi - lo >= 1000, f"Vertical HBT cut spacing at x={x}, y={lo},{hi}")
            require(hi - lo >= 1600, f"M10 landing spacing at x={x}, y={lo},{hi}")


def validate_plan(metadata, merged, plan, routed):
    """Reject lost pins, changed parents, duplicated sites and one-sided HBTs."""
    if "schema_version" in plan:
        require(plan["schema_version"] == 1, "Unsupported F3DGR route-plan schema")
        require(plan["dbu"] == merged["dbu"] and plan["boundary"] == merged["boundary"],
                "F3DGR route-plan units or interface layer changed")
    for index,layer in enumerate(merged.get("layers",[])):
        if layer.get("track_coordinates"):
            output_layers = routed.get("layers",[])
            require(index < len(output_layers) and output_layers[index].get("track_coordinates") == layer["track_coordinates"],
                    f"F3DGR dropped or changed exact nonuniform tracks on {layer['name']}; rebuild the F3DGR engine")
    expected = {net["index"]: net for net in merged["nets"]}
    parents = plan["parents"]
    require(Counter(p["index"] for p in parents) == Counter(expected.keys()),
            "Route plan must contain every parent exactly once")
    sites = {str(s["id"]): s for s in metadata["sites"] if not s.get("blocked", False)}
    terminals = {int(t["id"]): t for t in plan.get("terminals", [])}
    check_direct_hbts(metadata, plan)
    require(len(terminals) == len(plan.get("terminals",[])), "Duplicate HBT terminal ID")
    owners, used_sites = {}, {}
    subnet_names = set()
    sharing = plan.get("engine") == "f3dgr" and plan.get("metal_sharing") is True
    for parent in parents:
        original = expected[parent["index"]]
        require(parent["name"] == original["name"], "Parent name changed in F3DGR plan")
        real_pins, real_dies = [], set()
        ends = defaultdict(dict)
        for node, subnet in enumerate(parent["subnets"]):
            require(subnet["die"] in (0, 1), "Unknown die in route plan")
            key = (subnet["die"],subnet["name"])
            require(key not in subnet_names, "Duplicate subnet name within one die")
            subnet_names.add(key)
            require(subnet["pins"], "Empty F3DGR subnet")
            for instance, pin in subnet["pins"]:
                if pin != -1:
                    ref = metadata["pins"].get(f"{instance}:{pin}")
                    require(ref is not None, "Unknown original pin in route plan")
                    require(ref["die"] == subnet["die"], "Original pin assigned to wrong die")
                    real_pins.append((instance, pin))
                    real_dies.add(ref["die"])
                    continue
                require(instance in terminals, "HBT reference missing terminal metadata")
                terminal = terminals[instance]
                require(str(terminal["site_id"]) in sites, "HBT uses a blocked or unknown site")
                site = sites[str(terminal["site_id"]) ]
                require(terminal["position"] == [site["x"], site["y"]], "HBT moved off its legal site")
                require(used_sites.setdefault((site["x"], site["y"]), instance) == instance,
                        "Two HBT terminals occupy the same site")
                require(owners.setdefault(instance, parent["index"]) == parent["index"],
                        "HBT terminal shared by unrelated parent nets")
                require(subnet["die"] not in ends[instance],
                        f"Duplicate connection to HBT {instance} on die {subnet['die']}")
                ends[instance][subnet["die"]] = node
        require(Counter(real_pins) == Counter(tuple(p) for p in original["pins"]),
                f"Original pins lost or duplicated for {parent['name']}")
        _validate_subnet_tree(parent, ends, real_dies, bool(original["terminal_removed"]), sharing)
    require(set(terminals) == set(owners), "Orphan HBT terminal in route plan")
    require(len(routed["terminals"]) == len(terminals), "Routed design and plan disagree on terminals")
    return owners


def validate_grt_source(plan, engine):
    """Require a completed F3DGR pass with guides for every subnet."""
    require(engine == "f3dgr", "Expected F3DGR as the global router")
    require(plan.get("engine") == engine and plan.get("routing_performed") is True
            and plan.get("operation") == "route", "Expected completed F3DGR routing")
    require(all(subnet.get("guides") for parent in plan["parents"] for subnet in parent["subnets"]),
            "Missing F3DGR subnet guides")


def tcl_word(value):
    """Quote an arbitrary path as one Tcl word without interpolation."""
    return '"' + str(value).replace('\\', '\\\\').replace('"', '\\"').replace('$', '\\$').replace('[', '\\[').replace(']', '\\]').replace('\n', '\\n').replace('\r', '\\r') + '"'
