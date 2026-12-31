#!/usr/bin/env python3
"""Reassemble routed F3DGR subnets into the original physical design.

The source full-stack DEF owns components, IO, PG, constraints and parent net
identity. Only routed signal wires are replaced. HBT vias are real technology
vias, and a geometry connectivity check runs again after writing/reloading DEF.
"""
from collections import defaultdict
from pathlib import Path
import shutil
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from contract import RectIndex, bounds, check_direct_hbts, require
from odb_adapter import read_database, read_json, write_json, is_supply


def mapped_rule(source, block):
    if source is None:
        return None
    rule_name = source.getNonDefaultRule().getName()
    rule = block.findNonDefaultRule(rule_name) or block.getTech().findNonDefaultRule(rule_name)
    require(rule is not None, f"Missing original routing rule {rule_name}")
    layer_rule = rule.getLayerRule(block.getTech().findLayer(source.getLayer().getName()))
    require(layer_rule is not None, f"Missing layer of routing rule {rule_name}")
    require(layer_rule.getWidth() == source.getWidth() and layer_rule.getSpacing() == source.getSpacing(),
            f"Routing rule changed in die output: {rule_name}")
    return layer_rule


def copy_block_via(source, block, prefix):
    import odb
    name = prefix + source.getName()
    existing = block.findVia(name)
    if existing:
        return existing
    via = odb.dbVia.create(block,name)
    for box in source.getBoxes():
        layer = block.getTech().findLayer(box.getTechLayer().getName())
        require(layer is not None, "Via references an unknown physical layer")
        odb.dbBox.create(via,layer,box.xMin(),box.yMin(),box.xMax(),box.yMax())
    return via


def patch_rectangles(wire):
    """OpenDB builds without Python output typemaps for getRect(int&,...).

    dbWireOpcode.h encodes kRect followed by three kOperand entries.
    Only decode this known layout. Refuse malformed/unknown operands.
    """
    for i in range(wire.length()):
        if wire.getOpcode(i) & 0x1f == 14:
            require(i+3 < wire.length() and all(wire.getOpcode(i+j) == 11 for j in (1,2,3)),
                    "Unrecognized OpenDB patch rectangle encoding")
            yield tuple(wire.getData(i+j) for j in range(4))


def landing_endpoint(point, neighbor, width, landings):
    """Extend a flush wire end only within its own collinear HBT landing.

    A zero-extension path can end exactly at an ITerm edge. When the ITerm
    becomes a via, OpenDB orderWires needs a positive overlap. The additional
    rectangle must be a subset of that via's same-layer metal.
    """
    if len(point) != 3 or point[2] != 0 or width <= 0:
        return point
    x, y, _ = point
    for (cx, cy), (xl, xh, yl, yh) in landings:
        if not (xl < cx < xh and yl < cy < yh):
            continue
        if y == neighbor[1] == cy and width <= 2 * min(y - yl, yh - y):
            if (x == xl and neighbor[0] < x) or (x == xh and neighbor[0] > x):
                return (cx, cy, 0)
        if x == neighbor[0] == cx and width <= 2 * min(x - xl, xh - x):
            if (y == yl and neighbor[1] < y) or (y == yh and neighbor[1] > y):
                return (cx, cy, 0)
    return point


def landing_edits(wire, landings):
    """Only consider standalone, two-point paths. Never shift a via or a branch."""
    import odb
    decoder = odb.dbWireDecoder()
    decoder.begin(wire)
    edits = {}
    points = []
    layer = None
    ordinal = 0
    while True:
        op = decoder.next()
        ordinal += 1
        if op in (decoder.PATH, decoder.JUNCTION, decoder.END_DECODE):
            if layer and len(points) == 2:
                for i, (key, point) in enumerate(points):
                    new = landing_endpoint(point, points[1-i][1], width, landings[layer])
                    if new != point:
                        edits[key] = new
            if op == decoder.END_DECODE:
                return edits
            layer = decoder.getLayer().getName()
            if op != decoder.PATH or layer not in landings:
                layer = None
            width = decoder.getLayer().getWidth()
            points = []
        elif op == decoder.RULE:
            width = decoder.getRule().getWidth()
        elif op in (decoder.POINT, decoder.POINT_EXT):
            coords = decoder.getPoint() if op == decoder.POINT else decoder.getPoint_ext()
            points.append((ordinal, tuple(coords)))
        else:
            layer = None


def append_wire(source, target, prefix, private_instances=(), landings=None):
    """Copy geometric paths across DBs, remapping every layer/via/pin by name.

    Branches become independent paths at the same physical junction. This
    avoids copying database-local junction or terminal IDs between databases.
    Point extensions, patch rectangles and nondefault widths are preserved.
    """
    import odb
    wire = target.getWire() or odb.dbWire.create(target)
    block = target.getBlock()
    edits = landing_edits(source, landings) if landings else {}
    ordinal = 0
    dec, enc = odb.dbWireDecoder(), odb.dbWireEncoder()
    dec.begin(source)
    enc.append(wire)
    patches = None
    pending, rule = None, None
    while True:
        op = dec.next()
        ordinal += 1
        if op == dec.END_DECODE:
            break
        if op in (dec.PATH,dec.JUNCTION):
            pending = (block.getTech().findLayer(dec.getLayer().getName()), str(dec.getWireType()))
            rule = None
            continue
        require(op not in (dec.SHORT,dec.VWIRE), "Routed DEF contains a virtual short or virtual wire")
        if op == dec.RULE:
            require(pending is not None, "Mid-path nondefault-rule change is unsupported")
            rule = mapped_rule(dec.getRule(),block)
            continue
        if pending:
            if rule:
                enc.newPath(*pending,rule)
            else:
                enc.newPath(*pending)
            pending = None
        if op == dec.POINT:
            enc.addPoint(*dec.getPoint())
        elif op == dec.POINT_EXT:
            enc.addPoint(*(edits.get(ordinal) or dec.getPoint_ext()))
        elif op == dec.TECH_VIA:
            via = block.getTech().findVia(dec.getTechVia().getName())
            require(via is not None, "Routed DEF uses an unknown technology via")
            enc.addTechVia(via)
        elif op == dec.VIA:
            enc.addVia(copy_block_via(dec.getVia(),block,prefix))
        elif op == dec.RECT:
            try:
                offsets = dec.getRect()
            except TypeError:
                if patches is None:
                    patches = patch_rectangles(source)
                offsets = next(patches, None)
            require(offsets is not None and len(offsets) == 4, "Missing patch rectangle")
            enc.addRect(*offsets)
        elif op == dec.ITERM:
            old = dec.getITerm()
            if old.getInst().getName() in private_instances:
                # This verified terminal will be replaced by the physical bond.
                continue
            inst = block.findInst(old.getInst().getName())
            require(inst is not None, "Detailed routing introduced an unexpected instance")
            enc.addITerm(inst.findITerm(old.getMTerm().getName()))
        elif op == dec.BTERM:
            pin = block.findBTerm(dec.getBTerm().getName())
            if pin:
                enc.addBTerm(pin)
        else:
            require(False, f"Unsupported routed-wire opcode {op}")
    require(patches is None or next(patches, None) is None, "Unconsumed patch rectangle")
    enc.end()
    return len(edits)


class Connectivity:
    def __init__(self, pitch):
        self.parents = []
        self.indices = defaultdict(lambda: RectIndex(pitch))

    def root(self, index):
        while self.parents[index] != index:
            self.parents[index] = self.parents[self.parents[index]]
            index = self.parents[index]
        return index

    def join(self, a, b):
        self.parents[self.root(a)] = self.root(b)

    def add(self, layer, box):
        index = len(self.parents)
        self.parents.append(index)
        # A zero-width gap is electrical contact; DBU coordinates are integer.
        touching = [box[0]-1,box[1]+1,box[2]-1,box[3]+1]
        for other,other_index in self.indices[layer].overlapping(touching):
            self.join(index,other_index)
        self.indices[layer].add(box,index)
        return index

    def group(self, boxes):
        indices = [self.add(layer,box) for layer,box in boxes]
        for index in indices[1:]:
            self.join(indices[0],index)
        return indices


def check_net_connectivity(net, pitch, hbt_name=None, expected_bonds=()):
    import odb
    conn = Connectivity(pitch)
    wire = net.getWire()
    require(wire is not None, f"Missing detailed wire on {net.getName()}")
    iterator = odb.dbWirePathItr()
    iterator.begin(wire)
    path, shape = odb.dbWirePath(), odb.dbWirePathShape()
    physical_shapes = 0
    actual_bonds = []
    while iterator.getNextPath(path):
        require(not path.is_short, f"Virtual short in {net.getName()}")
        while iterator.getNextShape(shape):
            geom = shape.shape
            if geom.isVia():
                via = geom.getTechVia() or geom.getVia()
                x,y = geom.getViaXY()
                if hbt_name and via.getName() == hbt_name:
                    actual_bonds.append((x, y))
                boxes = []
                for box in via.getBoxes():
                    layer = box.getTechLayer()
                    if str(layer.getType()) == "ROUTING":
                        boxes.append((layer.getName(),[box.xMin()+x,box.xMax()+x,box.yMin()+y,box.yMax()+y]))
                require(len(boxes)>=2, "Via does not connect two routing layers")
                conn.group(boxes)
                physical_shapes += len(boxes)
            else:
                conn.add(geom.getTechLayer().getName(),bounds(geom))
                physical_shapes += 1
    if hbt_name:
        require(sorted(actual_bonds) == sorted(expected_bonds),
                f"Physical HBT coordinates or parent changed for {net.getName()}")
    require(physical_shapes, f"Empty detailed geometry for {net.getName()}")
    for pin in net.getITerms():
        boxes = [(layer.getName(),bounds(rect)) for layer,rect in pin.getGeometries()
                 if str(layer.getType()) == "ROUTING"]
        require(boxes, f"Missing terminal geometry on {net.getName()}")
        conn.group(boxes)
    for bterm in net.getBTerms():
        boxes = [(box.getTechLayer().getName(),bounds(box))
                 for pin in bterm.getBPins() for box in pin.getBoxes()
                 if str(box.getTechLayer().getType()) == "ROUTING"]
        require(boxes, f"Missing external IO geometry on {net.getName()}")
        conn.group(boxes)
    components = len({conn.root(i) for i in range(len(conn.parents))})
    require(components == 1, f"Physical routing disconnected for {net.getName()}: {components} components")
    return physical_shapes


def check_net_layers(net, allowed_layers, forbidden_cut=None):
    """A private die route may not escape through the other die or HBT cut."""
    import odb
    if not net.getWire():
        return
    iterator = odb.dbWirePathItr()
    iterator.begin(net.getWire())
    path, shape = odb.dbWirePath(), odb.dbWirePathShape()
    while iterator.getNextPath(path):
        while iterator.getNextShape(shape):
            geometry = shape.shape
            if geometry.isVia():
                via = geometry.getTechVia() or geometry.getVia()
                if forbidden_cut is not None:
                    require(all(box.getTechLayer().getName() != forbidden_cut for box in via.getBoxes()),
                            f"Unplanned bonding cut on {net.getName()}: {via.getName()}")
                layers = {box.getTechLayer().getName() for box in via.getBoxes()
                          if str(box.getTechLayer().getType()) == "ROUTING"}
                require(len(layers) >= 2, f"Incomplete via in {net.getName()}")
            else:
                layers = {geometry.getTechLayer().getName()}
            require(layers <= allowed_layers,
                    f"Private die route leaves its allowed layers on {net.getName()}: {sorted(layers-allowed_layers)}")


def identity(block):
    special = []
    for net in block.getNets():
        for swire in net.getSWires():
            for box in swire.getWires():
                via = box.getTechVia() or box.getBlockVia()
                special.append((net.getName(),via.getName() if via else box.getTechLayer().getName(),
                                tuple(bounds(box)),tuple(box.getViaXY()) if via else ()))
    return {
        "instances": sorted((i.getName(),i.getMaster().getName(),tuple(i.getOrigin()),str(i.getOrient()),str(i.getPlacementStatus())) for i in block.getInsts()),
        "nets": sorted((n.getName(),str(n.getSigType()),n.getNonDefaultRule().getName() if n.getNonDefaultRule() else "",
                        tuple(sorted((t.getInst().getName(),t.getMTerm().getName()) for t in n.getITerms())),
                        tuple(sorted(t.getName() for t in n.getBTerms()))) for n in block.getNets()),
        "ports": sorted((t.getName(),str(t.getIoType()),str(t.getSigType()),
                         tuple(sorted((str(p.getPlacementStatus()),b.getTechLayer().getName(),*bounds(b)) for p in t.getBPins() for b in p.getBoxes()))) for t in block.getBTerms()),
        "special_geometry": sorted(special)}


def encode_patch_segments(path, tech, *, stack=False):
    """Preserve exact rectangular metal using zero-extension DEF paths.

    RCX can mark standalone RECT paths disconnected. Only rewrite a patch
    anchored on its centerline at one end, with the layer's default width.
    Leave other patches untouched for the full-stack physical checks.
    """
    import re
    pattern = re.compile(
        r'((?:NEW|ROUTED) (\S+) (?:TAPER )?)\( (-?\d+) (-?\d+) \) RECT '
        r'\( (-?\d+) (-?\d+) (-?\d+) (-?\d+) \)(?=\s*(?:;|$))')
    widths = {layer.getName():layer.getWidth() for layer in tech.getLayers()
              if str(layer.getType()) == "ROUTING"}
    stats = {"converted":0, "retained":0}
    # A patch inside a straight-through junction is already represented by
    # the two default-width paths meeting there. Encoding a third, overlapping
    # segment ending at the junction can make OpenDB orderWires lose a branch.
    # Track only ordinary two-point paths in the *current* signal net. Never
    # infer coverage from vias, another patch, NDRs or non-default extensions.
    ordinary = re.compile(
        r'\s*(?:NEW|\+ ROUTED) (\S+) \( (-?\d+) (-?\d+) \) \( (\*|-?\d+) (\*|-?\d+) \)\s*$')
    junctions = {}
    if stack:
        stats["covered_at_junction"] = 0

    def remember(line):
        m = ordinary.fullmatch(line)
        if not m:
            return
        layer, x, y, u, v = m.groups()
        x, y = int(x), int(y)
        u, v = x if u == "*" else int(u), y if v == "*" else int(v)
        if (x == u) == (y == v):
            return
        for a, b, da, db in ((x, y, u-x, v-y), (u, v, x-u, y-v)):
            spans = junctions.setdefault((layer, a, b, da == 0), [0, 0])
            spans[0] = min(spans[0], da + db)
            spans[1] = max(spans[1], da + db)

    def redundant(m):
        if not m or not m[1].startswith("NEW "):
            return False
        x, y, xl, yl, xh, yh = map(int, m.groups()[2:])
        width = widths.get(m[2])
        if yl == -yh and 2*yh == width and xl*xh == 0 and xl < xh:
            vertical, lo, hi = False, xl, xh
        elif xl == -xh and 2*xh == width and yl*yh == 0 and yl < yh:
            vertical, lo, hi = True, yl, yh
        else:
            return False
        left, right = junctions.get((m[2], x, y, vertical), (0, 0))
        return left < 0 < right and left <= lo and hi <= right

    def segment(match):
        prefix, layer, *coords = match.groups()
        x,y,x1,y1,x2,y2 = map(int, coords)
        width = widths.get(layer)
        if y1 == -y2 and 2*y2 == width and x1*x2 == 0 and x1 < x2:
            result = f"{prefix}( {x+x1} {y} 0 ) ( {x+x2} * 0 )"
        elif x1 == -x2 and 2*x2 == width and y1*y2 == 0 and y1 < y2:
            result = f"{prefix}( {x} {y+y1} 0 ) ( * {y+y2} 0 )"
        else:
            return match[0]
        stats["converted"] += 1
        return result
    temporary = path.with_suffix(".segments.def")
    nets = track = False
    with path.open() as src, temporary.open("w") as dst:
        for line in src:
            if line.startswith("NETS "):
                nets = True
            elif line.startswith("END NETS"):
                nets = False
            if nets and stack:
                if line.lstrip().startswith("- "):
                    junctions.clear()
                    track = True
                if "NONDEFAULTRULE" in line or " TAPER " in line:
                    track = False
                if track:
                    remember(line)
                    if " RECT (" in line:
                        candidate = line.strip().removesuffix(";").rstrip()
                        if redundant(pattern.fullmatch(candidate)):
                            stats["covered_at_junction"] += 1
                            if ";" in line:
                                dst.write("      ;\n")
                            continue
            if nets and " RECT (" in line:
                line = pattern.sub(segment,line)
                stats["retained"] += line.count(" RECT (")
            dst.write(line)
    temporary.replace(path)
    return stats


def check_stack_subnet(net, subnet, properties, pins, hbts, *, split=False):
    """Check both sides of every split, including original ports, against the GR plan."""
    expected_terms, expected_ports = set(), set()
    for instance, index in subnet["pins"]:
        if index == -1:
            name = hbts[str(instance)]["name"]
            if split:
                expected_ports.add(name)
            else:
                expected_terms.add((name, ("BOT", "TOP")[subnet["die"]]))
        else:
            ref = pins[f"{instance}:{index}"]
            require(ref["die"] == subnet["die"], "Foreign pin in routed subnet")
            if ref["kind"] == "iterm":
                expected_terms.add((ref["inst"], ref["pin"]))
            else:
                expected_ports.add(ref["name"])
    terms = {(t.getInst().getName(), t.getMTerm().getName()) for t in net.getITerms()}
    ports = {t.getName() for t in net.getBTerms()}
    require(terms == expected_terms and ports == expected_ports,
            f"DRT changed subnet connectivity on {net.getName()}")
    ndr = net.getNonDefaultRule()
    require((ndr.getName() if ndr else None) == properties.get("ndr") and
            str(net.getSigType()) == properties["sig_type"] and not net.isSpecial(),
            f"DRT changed net type or NDR on {net.getName()}")


def assemble(request):
    import odb
    from stack_input import (PIN_NAMES, check_split_hbts, check_stack_hbts, stack_landing_pads,
                             stack_layers, stack_net_name)
    work = Path(request["work_dir"])
    metadata = read_json(work/"adapter.json")
    plan = read_json(work/"validated_plan.json")
    check_direct_hbts(metadata, plan)
    material = read_json(work/"materialization.json")
    stacked = "stack_def" in request
    require(stacked == (material.get("drt_mode", "split") == "stack"),
            "Route and materialization modes disagree")
    db, block = read_database(metadata["lefs"],metadata["input_def"])
    original_identity = identity(block)
    profile = metadata["profile"]
    layers = stack_layers(profile)
    pads = stack_landing_pads(db.getTech(), profile, metadata["via_boxes"], metadata["dbu"])
    require(pads == metadata.get("stack_landing_pads", {}), "HBT landing metal differs from plan")
    private_instances = set()
    landing_count = 0
    landings = defaultdict(lambda: defaultdict(list))
    subnet_counts = [0, 0]
    if stacked:
        require("bottom_def" not in request and "top_def" not in request, "Ambiguous stack route input")
        stack_db, stack_block = read_database(metadata["lefs"] + [str(work/"stack/hbt.lef")],
                                              request["stack_def"])
        check_stack_hbts(stack_block, metadata, plan, material)
        private_instances = {entry["name"] for entry in material["hbt_instances"].values()}
        parents = {p["name"] for p in plan["parents"]}
        expected_nets = {n.getName() for n in block.getNets()} - parents
        expected_nets.update(stack_net_name(s) for p in plan["parents"] for s in p["subnets"])
        require(expected_nets == {n.getName() for n in stack_block.getNets()},
                "Stack DRT changed the net set")
    hbts = material["hbt_instances" if stacked else "hbt_ports"]
    # Split views may use the same net name on opposite dies.
    for entry in hbts.values():
        for die, side in enumerate(PIN_NAMES):
            pin = entry["pins"][side]
            for box in pin["boxes"]:
                landings[die, pin["net"]][pin["layer"]].append((entry["position"], box))
    for parent in plan["parents"]:
        net = block.findNet(parent["name"])
        require(net is not None, "Original parent net disappeared")
        if net.getWire():
            odb.dbWire.destroy(net.getWire())
    for die, name in enumerate(("bottom","top")):
        if stacked:
            die_block = stack_block
        else:
            die_db, die_block = read_database(metadata["lefs"],request[name+"_def"])
            check_split_hbts(die_block, metadata, plan, material, die)
        if die == 0:
            source_grid = die_block.getGCellGrid()
            require(source_grid is not None, "Detailed router did not provide a GCell grid")
            grid = block.getGCellGrid() or odb.dbGCellGrid.create(block)
            grid.resetGrid()
            for axis in ("X","Y"):
                for i in range(getattr(source_grid,"getNumGridPatterns"+axis)()):
                    getattr(grid,"addGridPattern"+axis)(*getattr(source_grid,"getGridPattern"+axis)(i))
        if not stacked or die == 0:
            expected_instances = {n for n,i in metadata["instances"].items() if stacked or i["die"] == die}
            require({i.getName() for i in die_block.getInsts()} == expected_instances | private_instances,
                    "Detailed router changed the instance set")
            for inst in die_block.getInsts():
                if inst.getName() in private_instances:
                    continue
                original = block.findInst(inst.getName())
                require(inst.getMaster().getName() == original.getMaster().getName()
                        and inst.getOrigin() == original.getOrigin() and str(inst.getOrient()) == str(original.getOrient()),
                        f"Detailed router changed original placement/master: {inst.getName()}")
        allowed = set(layers[die])
        for parent in plan["parents"]:
            target = block.findNet(parent["name"])
            for subnet in parent["subnets"]:
                if subnet["die"] != die:
                    continue
                source_net = die_block.findNet(stack_net_name(subnet) if stacked else subnet["name"])
                require(source_net is not None, "Detailed router dropped a F3DGR subnet")
                check_stack_subnet(source_net, subnet, metadata["net_properties"][parent["name"]],
                                   metadata["pins"], hbts, split=not stacked)
                subnet_counts[die] += 1
                if len(subnet["pins"]) <= 1 and source_net.getWire() is None:
                    continue
                check_net_layers(source_net, allowed, profile["hbt_cut_layer"])
                check_net_connectivity(source_net,metadata["dbu"]*2)
                landing_count += append_wire(source_net.getWire(), target, f"__F3DGR_{name}_",
                                             private_instances, landings.get((die, source_net.getName())))
    terminal_owners = material["terminal_owners"]
    parent_names = {p["index"]:p["name"] for p in plan["parents"]}
    via = db.getTech().findVia(metadata["profile"]["hbt_via"])
    stack = [db.getTech().findVia(n) for n in metadata["profile"].get("bottom_access_stack", [])]
    expected_bonds = defaultdict(list)
    pad_count = 0
    for terminal in plan["terminals"]:
        owner = terminal_owners[str(terminal["id"])]
        net = block.findNet(parent_names[owner])
        expected_bonds[parent_names[owner]].append(tuple(terminal["position"]))
        wire = net.getWire() or odb.dbWire.create(net)
        enc = odb.dbWireEncoder()
        enc.append(wire)
        enc.newPath((stack[0] if stack else via).getBottomLayer(),"ROUTED")
        enc.addPoint(*terminal["position"])
        for access in stack:
            enc.addTechVia(access)
        enc.addTechVia(via)
        # Restore the physical metal reserved by each temporary pin. Use
        # explicit zero extensions so that the span exactly matches the pin.
        if pads:
            x, y = terminal["position"]
            for layer_name, (xl, xh, yl, yh) in pads.items():
                layer = db.getTech().findLayer(layer_name)
                enc.newPath(layer, "ROUTED")
                if str(layer.getDirection()) == "HORIZONTAL":
                    enc.addPoint(x+xl, y, 0)
                    enc.addPoint(x+xh, y, 0)
                else:
                    enc.addPoint(x, y+yl, 0)
                    enc.addPoint(x, y+yh, 0)
                pad_count += 1
        enc.end()
    require(identity(block) == original_identity, "Reassembly changed original design identity")
    output_dir = Path(request["output_dir"])
    output_dir.mkdir(parents=True,exist_ok=True)
    final_def = output_dir/"5_route.def"
    odb.write_def(block,str(final_def))
    patch_stats = encode_patch_segments(final_def, db.getTech(), stack=stacked)
    # Check the portable public artifact, not only the in-memory database.
    checked_db, checked = read_database(metadata["lefs"],final_def)
    require(identity(checked) == original_identity, "DEF round trip changed original design identity")
    count, shapes = 0, 0
    for net in checked.getNets():
        if not is_supply(net) and not net.isSpecial() and net.getTermCount()>1:
            shapes += check_net_connectivity(net, metadata["dbu"]*2, metadata["profile"]["hbt_via"],
                                             expected_bonds.get(net.getName(), ()))
            count += 1
    shutil.copyfile(request["input_v"],output_dir/"5_route.v")
    shutil.copyfile(request["input_sdc"],output_dir/"5_route.sdc")
    write_json(work/"assembly.json", {"patch_rectangles": patch_stats, "connectivity_unchanged": True, "masters_unchanged": True,
        "drt_mode": "stack" if stacked else "split", "fixed_hbt_instances_checked": len(private_instances),
        "fixed_hbt_ports_checked": 0 if stacked else 2 * len(hbts),
        "flush_ends_extended_inside_landing": landing_count,
        "minimum_area_pads": pad_count,
        "subnets_checked": dict(zip(("bottom", "top"), subnet_counts)),
        "hbt_positions_checked": True, "physical_connectivity_checked": True, "checked_nets": count, "checked_shapes": shapes,
        "hbt_count": len(plan["terminals"]), "instance_count":len(metadata["instances"])})


if __name__ == "__main__":
    from odb_adapter import main
    main()
