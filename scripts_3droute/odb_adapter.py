#!/usr/bin/env python3
"""OpenDB bridge between Union's full-stack DEF and F3DGR's private data.

Run with an OpenROAD build that includes Python. F3DGR_ADAPTER_REQUEST names a
JSON request; this avoids relying on OpenROAD forwarding script arguments.
Only LEF, DEF and guide files cross OpenROAD-version boundaries.
"""
import argparse
from decimal import Decimal
import json
import math
import os
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from contract import (ContractError, RectIndex, bounds, grid_for_sites,
                      intersects, require, required_site_pitch, tcl_word,
                      thin_tracks, track_model, transform_box, uses_direct_m10, validate_grt_source, validate_plan)


def read_json(path):
    return json.loads(Path(path).read_text())


def write_json(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2) + "\n")


def read_database(lefs, definition):
    import odb
    db = odb.dbDatabase.create()
    for lef in lefs:
        require(Path(lef).is_file(), f"Missing LEF: {lef}")
        odb.read_lef(db, str(lef))
    odb.read_def(db.getTech(), str(definition))
    require(db.getChip() is not None, f"No design loaded from {definition}")
    return db, db.getChip().getBlock()


def is_supply(net_or_pin):
    return str(net_or_pin.getSigType()) in ("POWER", "GROUND")


def box_record(layer, rect, layer_indices):
    name = layer.getName() if layer else None
    return {"layer": layer_indices[name], "bounds": bounds(rect)} if name in layer_indices else None


def iterm_shapes(iterm, layer_indices):
    return [box_record(layer, rect, layer_indices)
            for layer, rect in iterm.getGeometries() if layer.getName() in layer_indices]


def bterm_shapes(bterm, layer_indices):
    return [box_record(box.getTechLayer(), box, layer_indices)
            for pin in bterm.getBPins() for box in pin.getBoxes()
            if box.getTechLayer().getName() in layer_indices]


def die_for_shapes(shapes, boundary, label):
    dies = {int(shape["layer"] > boundary) for shape in shapes}
    require(len(dies) == 1, f"{label}: missing routing geometry or pin spanning both dies")
    return dies.pop()


def tracks_for(block, layer, axis):
    grid = block.findTrackGrid(layer)
    require(grid is not None, f"Input DEF has no TRACKS for {layer.getName()}")
    tracks = list(grid.getGridX() if axis == 0 else grid.getGridY())
    require(len(tracks) >= 2, f"Input DEF has too few tracks for {layer.getName()}")
    return sorted(set(tracks))


def layer_record(block, layer, index, dbu):
    horizontal = str(layer.getDirection()) == "HORIZONTAL"
    tracks = tracks_for(block, layer, 1 if horizontal else 0)
    track_data = track_model(tracks, int(layer.getPitchY() if horizontal else layer.getPitchX()))
    spacing = int(layer.getSpacing())
    # F3DGR's global router uses conservative scalar spacing. Exact LEF rules
    # remain in OpenROAD for pin access, detailed routing and DRC.
    eol_rules = list(layer.getTechLayerSpacingEolRules())
    eol_spacing = max([spacing] + [r.getEolSpace() for r in eol_rules])
    eol_width = max([0] + [r.getEolWidth() for r in eol_rules])
    eol_within = max([0] + [r.getEolWithin() for r in eol_rules])
    area = float(layer.getArea()) * dbu * dbu
    width = int(layer.getWidth())
    # Match the F3DGR OpenDB adapter's LEF units, including both wire edges.
    return {"resistance_per_square": float(layer.getResistance()),
            "capacitance_per_square_distance": float(layer.getCapacitance())
                + 2 * float(layer.getEdgeCapacitance()) * dbu / width,
            "name": layer.getName(), "index": index, "direction": int(not horizontal),
            "width": width, "min_width": int(layer.getMinWidth() or width),
            **track_data, "min_area": area,
            "min_length": int(math.ceil(area / max(1, width))),
            "parallel_width": [0], "parallel_length": [0], "parallel_spacing": [[spacing]],
            "default_spacing": spacing, "max_eol_spacing": eol_spacing,
            "max_eol_width": eol_width, "max_eol_within": eol_within}


def physical_obstacles(block):
    """Return real-layer boxes, including transformed macro OBS and PG vias."""
    import odb
    result = []
    for obs in block.getObstructions():
        box = obs.getBBox()
        result.append((box.getTechLayer().getName(), bounds(box)))
    for inst in block.getInsts():
        for obs in inst.getMaster().getObstructions():
            result.append((obs.getTechLayer().getName(),
                           transform_box(bounds(obs), str(inst.getOrient()), inst.getOrigin())))
        for pin in inst.getITerms():
            if is_supply(pin):
                result.extend((layer.getName(), bounds(rect)) for layer, rect in pin.getGeometries())
    for net in block.getNets():
        for swire in net.getSWires():
            for box in swire.getWires():
                via = box.getTechVia() or box.getBlockVia()
                if via:
                    x, y = box.getViaXY()
                    for vb in via.getBoxes():
                        b = bounds(vb)
                        result.append((vb.getTechLayer().getName(), [b[0]+x, b[1]+x, b[2]+y, b[3]+y]))
                else:
                    result.append((box.getTechLayer().getName(), bounds(box)))
    return result


def make_sites(block, tech, profile, obstacle_boxes, stack_pads=None):
    via = tech.findVia(profile["hbt_via"])
    require(via is not None, "Configured HBT via is missing from technology")
    via_boxes = [(b.getTechLayer().getName(), bounds(b)) for b in via.getBoxes()]
    expected = {profile["bottom_layers"][-1], profile["top_layers"][0], profile["hbt_cut_layer"]}
    require({name for name, _ in via_boxes} == expected, "HBT via does not bridge the configured interface")
    keepout_boxes = list(via_boxes)
    for name in profile["hbt_access_vias"]:
        access = tech.findVia(name)
        require(access is not None, f"Missing configured HBT access via {name}")
        require(access.getBottomLayer().getName() in expected or access.getTopLayer().getName() in expected,
                "Configured HBT access via does not reach the interface")
        keepout_boxes.extend((b.getTechLayer().getName(), bounds(b)) for b in access.getBoxes())
    # Reserve the complete HBT landing stack before site selection.
    stack = profile.get("bottom_access_stack", [])
    if stack:
        layers = profile["bottom_layers"]
        require(len(stack) < len(layers)-1, "Invalid bottom access depth")
        for i, name in enumerate(stack, start=len(layers)-len(stack)-1):
            access = tech.findVia(name)
            require(access is not None and access.getBottomLayer().getName() == layers[i]
                    and access.getTopLayer().getName() == layers[i+1],
                    f"Invalid bottom access transition {name}")
            shapes = [(b.getTechLayer().getName(), bounds(b)) for b in access.getBoxes()]
            keepout_boxes.extend(shapes)
            if name == stack[0]:
                via_boxes.extend((n,b) for n,b in shapes if n == layers[i])
    from stack_input import stack_landing_pads
    if stack_pads is None:
        stack_pads = {}
    stack_pads.update(stack_landing_pads(tech, profile, via_boxes, block.getDbUnitsPerMicron()))
    keepout_boxes.extend(stack_pads.items())
    spacings = {name: int(tech.findLayer(name).getSpacing()) for name,_ in keepout_boxes}
    pitch_x, pitch_y = required_site_pitch(keepout_boxes, spacings)
    direct = uses_direct_m10(profile)
    if direct:
        from direct_hbt import mask_column, read_rules
        cut_x, cut_y = read_rules(tech, profile, block.getDbUnitsPerMicron(), via_boxes, spacings)
        # Grid resolution and simultaneous occupancy have different limits.
        # X comes from M10, Y from M6_m. Keep the M10 pad rule for occupancy.
        pad_y = pitch_y
        pitch_x = max(pitch_x, cut_x)
        pitch_y = max([cut_y] + [b[3]-b[2]+spacings[n] for n,b in keepout_boxes if n != "M10"])
        # The directional experiment uses its larger clearance to obstacles.
        spacings["hb_layer"] = cut_x - tech.findLayer("hb_layer").getWidth()
    bottom, top = (tech.findLayer(profile[key][idx]) for key, idx in (("bottom_layers", -1), ("top_layers", 0)))
    require(str(bottom.getDirection()) != str(top.getDirection()),
            "Interface layers must have orthogonal preferred tracks")
    x_layer = bottom if str(bottom.getDirection()) == "VERTICAL" else top
    y_layer = top if str(top.getDirection()) == "HORIZONTAL" else bottom
    die = bounds(block.getDieArea())
    xl = max(-b[0] for _, b in keepout_boxes)
    xh = max(b[1] for _, b in keepout_boxes)
    yl = max(-b[2] for _, b in keepout_boxes)
    yh = max(b[3] for _, b in keepout_boxes)
    xs = thin_tracks([x for x in tracks_for(block, x_layer, 0) if die[0]+xl < x < die[1]-xh], pitch_x)
    if stack:
        landing = tech.findLayer(layers[-len(stack)-1])
        require(str(landing.getDirection()) == "VERTICAL", "Expected vertical landing tracks")
        landing_x = set(tracks_for(block, landing, 0))
        xs = [x for x in xs if x in landing_x]
    y_tracks = tracks_for(block, y_layer, 1)
    if "hbt_row_reference" in profile:
        ref = profile["hbt_row_reference"]
        require(ref in profile["bottom_layers"] and not stack,
                "HBT row reference requires a routable bottom metal")
        reference = tech.findLayer(ref)
        require(reference is not None and str(reference.getDirection()) == "HORIZONTAL",
                "HBT row reference must be horizontal")
        y_tracks = sorted(set(y_tracks).intersection(tracks_for(block, reference, 1)))
    ys = thin_tracks([y for y in y_tracks if die[2]+yl < y < die[3]-yh], pitch_y)
    require(xs and ys, "No legal HBT tracks fit inside the die")
    indices = {name: RectIndex(max(pitch_x, pitch_y)) for name in spacings}
    # On a single-column LEF PRL table, width alone determines clearance.
    # The no-argument OpenDB query gives only the default spacing.
    width_layers = {}
    for name in profile.get("width_spacing_layers", []):
        require(name in spacings, f"Unknown HBT keepout layer {name}")
        width_layers[name] = tech.findLayer(name)
    for name, box in obstacle_boxes:
        if name in indices:
            space = spacings[name]
            if name in width_layers:
                width = min(box[1]-box[0], box[3]-box[2])
                space = max(space, width_layers[name].getSpacing(width, 0))
            indices[name].add([box[0]-space, box[1]+space, box[2]-space, box[3]+space])
    sites = []
    for ix, x in enumerate(xs):
        start = len(sites)
        for iy, y in enumerate(ys):
            blocked = any(next(indices[name].overlapping([b[0]+x, b[1]+x, b[2]+y, b[3]+y]), None)
                          for name, b in keepout_boxes)
            sites.append({"id": f"hbt_{ix}_{iy}", "x": x, "y": y, "blocked": bool(blocked)})
        if direct:
            mask_column(sites[start:], pad_y, reverse=bool(ix % 2))
    require(any(not s["blocked"] for s in sites), "Every HBT site is blocked by existing geometry")
    return sites, via_boxes, [grid_for_sites(xs, die[0], die[1]), grid_for_sites(ys, die[2], die[3])]


def export(request):
    profile = read_json(request["profile"])
    require(profile.get("schema_version") == 1, "Unsupported F3DGR platform profile")
    work = Path(request["work_dir"])
    work.mkdir(parents=True, exist_ok=True)
    lefs = [str(Path(p).resolve()) for p in request["lefs"]]
    original_def = str(Path(request["input_def"]).resolve())
    db, block = read_database(lefs, original_def)
    tech = db.getTech()
    dbu = block.getDbUnitsPerMicron()
    # GR consumes the original platform profile in every pass. Keep DRT
    # overrides separate until the guides are snapped for each private DEF.
    overrides = {k: request[k] for k in ("bottom_drt_gcell_pitch_um", "top_drt_gcell_pitch_um")
                 if k in request}
    split = request.get("drt_mode") == "split"
    if split and "split_top_drt_gcell_pitch_um" in profile:
        overrides.setdefault("top_drt_gcell_pitch_um", profile["split_top_drt_gcell_pitch_um"])
    names = profile["bottom_layers"] + ["__F3DGR_INTERFACE__"] + profile["top_layers"]
    boundary = len(profile["bottom_layers"])
    layer_indices = {name: i for i, name in enumerate(names) if i != boundary}
    actual = {l.getName() for l in tech.getLayers() if str(l.getType()) == "ROUTING"}
    require(set(layer_indices) == actual, "F3DGR profile must describe every routing layer exactly once")
    require(len(layer_indices) == len(names)-1, "Duplicate layer name in F3DGR profile")
    layers = []
    for i, name in enumerate(names):
        layer = tech.findLayer(name if i != boundary else profile["bottom_layers"][-1])
        record = layer_record(block, layer, i, dbu)
        record["name"] = name
        layers.append(record)
    if split and "split_m10_x_pitch_um" in profile:
        pitch = profile["split_m10_x_pitch_um"]
        m10 = layers[layer_indices["M10"]]
        require(m10["direction"] == 1 and "track_coordinates" not in m10
                and m10["pitch"] == Decimal(str(pitch)) * dbu,
                f"Split DRT requires uniform M10 X tracks at {pitch} um. "
                "Regenerate the CTS input with the current platform make_tracks.tcl")
    physical = physical_obstacles(block)
    # Protect the same metal whether DRT sees a macro pin or a fixed port.
    stack_pads = {}
    sites, via_boxes, gridlines = make_sites(block, tech, profile, physical, stack_pads)
    merged = {"dbu": dbu, "die_region": bounds(block.getDieArea()), "layers": layers,
              "macros": [], "instances": [], "nets": [],
              "obstacles": [{"layer": layer_indices[n], "bounds": b} for n, b in physical if n in layer_indices],
              "boundary": boundary, "gridlines": gridlines,
              "terminal_shape_template": next(b for n, b in via_boxes if n == profile["hbt_cut_layer"])}
    metadata = {"schema_version": 1, "input_def": original_def, "lefs": lefs,
                "profile": profile, "drt_grid_overrides": overrides, "dbu": dbu, "layer_names": names,
                "pins": {}, "instances": {}, "net_properties": {}, "sites": sites,
                "via_boxes": [[name, box] for name, box in via_boxes]}
    metadata["stack_landing_pads"] = stack_pads
    iterm_refs, bterm_refs = {}, {}
    for inst in block.getInsts():
        index = len(merged["instances"])
        pin_names, shapes = [], []
        dies = set()
        for iterm in inst.getITerms():
            if is_supply(iterm):
                continue
            geometry = iterm_shapes(iterm, layer_indices)
            # Disconnected library pins may lack access geometry; connected
            # signal pins are always required and checked below.
            if not geometry and iterm.getNet() is None:
                continue
            die = die_for_shapes(geometry, boundary, iterm.getName())
            dies.add(die)
            pin_index = len(pin_names)
            pin_name = iterm.getMTerm().getName()
            pin_names.append(pin_name)
            shapes.append(geometry)
            iterm_refs[(inst.getName(), pin_name)] = [index, pin_index]
            metadata["pins"][f"{index}:{pin_index}"] = {"kind": "iterm", "inst": inst.getName(), "pin": pin_name, "die": die,
                "driver": str(iterm.getMTerm().getIoType()) == "OUTPUT"}
        if not dies:
            master = inst.getMaster().getName()
            dies = {0} if master.endswith(profile["bottom_master_suffix"]) else ({1} if master.endswith(profile["top_master_suffix"]) else set())
        require(len(dies) == 1, f"Cannot assign instance {inst.getName()} to one die")
        metadata["instances"][inst.getName()] = {"die": dies.pop(), "master": inst.getMaster().getName()}
        merged["macros"].append({"name": f"__F3DGR_CELL_{index}", "orientation": 0,
                                 "pin_indices": [[n,i] for i,n in enumerate(pin_names)],
                                 "pin_names": [[i,n] for i,n in enumerate(pin_names)], "pins": shapes, "obstacles": []})
        merged["instances"].append({"name": inst.getName(), "index": index, "kind": 0,
                                   "position": [0,0], "macro": len(merged["macros"])-1})
    for bterm in block.getBTerms():
        if is_supply(bterm):
            continue
        geometry = bterm_shapes(bterm, layer_indices)
        die = die_for_shapes(geometry, boundary, bterm.getName())
        index = len(merged["instances"])
        name = f"__F3DGR_IO_{index}"
        merged["macros"].append({"name": name, "orientation": 0, "pin_indices": [["P",0]],
                                 "pin_names": [[0,"P"]], "pins": [geometry], "obstacles": []})
        merged["instances"].append({"name": name, "index": index, "kind": 0,
                                   "position": [0,0], "macro": len(merged["macros"])-1})
        metadata["pins"][f"{index}:0"] = {"kind": "bterm", "name": bterm.getName(), "die": die,
            "driver": str(bterm.getIoType()) == "INPUT"}
        bterm_refs[bterm.getName()] = [index,0]
    for net in block.getNets():
        if is_supply(net):
            continue
        require(not net.isSpecial(), f"Special signal net {net.getName()} needs explicit adapter support")
        pins = [iterm_refs[(t.getInst().getName(),t.getMTerm().getName())] for t in net.getITerms()]
        pins += [bterm_refs[t.getName()] for t in net.getBTerms()]
        if len(pins) < 2:
            continue
        dies = {metadata["pins"][f"{i}:{p}"]["die"] for i,p in pins}
        index = len(merged["nets"])
        metadata["net_properties"][net.getName()] = {"sig_type": str(net.getSigType()),
            "ndr": net.getNonDefaultRule().getName() if net.getNonDefaultRule() else None}
        merged["nets"].append({"index": index, "name": net.getName(), "pins": pins, "terminal_removed": len(dies)>1})
    require(merged["nets"], "No routable signal nets in input DEF")
    write_json(work / "merged_design.json", merged)
    write_json(work / "sites.json", {"sites": sites})
    write_json(work / "adapter.json", metadata)
    def axis_stats(axis):
        values = sorted({s[axis] for s in sites})
        return {"count": len(values), "first": values[0], "last": values[-1],
                "steps_dbu": sorted({b-a for a,b in zip(values, values[1:])})}
    write_json(work / "export_summary.json", {"site_grid": {a: axis_stats(a) for a in "xy"}, "instances": len(metadata["instances"]),
               "masked_by_m10_landing": sum(s.get("blocked_by") == "M10_landing" for s in sites),
               "signal_nets": len(merged["nets"]), "cross_die_nets": sum(n["terminal_removed"] for n in merged["nets"]),
               "hbt_sites": len(sites), "legal_hbt_sites": sum(not s["blocked"] for s in sites), "dbu": dbu,
               "nonuniform_track_layers": [layer["name"] for layer in layers if layer.get("track_coordinates")],
               "drt_grid_pitch_dbu": drt_grid_pitch(merged, die_grid_profile(profile, 0, overrides)),
               "top_drt_grid_pitch_dbu": drt_grid_pitch(merged, die_grid_profile(profile, 1, overrides)),
               "macro_instances": sum(inst.isBlock() for inst in block.getInsts())})


def physical_pin_shapes(merged, pin):
    instance, index = pin
    require(index >= 0, "Expected an original signal pin")
    return merged["macros"][merged["instances"][instance]["macro"]]["pins"][index]


def die_grid_profile(profile, die, overrides=None):
    key = ("bottom_drt_gcell_pitch_um", "top_drt_gcell_pitch_um")[die]
    if overrides and key in overrides:
        return dict(profile, drt_gcell_pitch_um=overrides[key])
    if die == 1 and "top_drt_gcell_pitch_um" in profile:
        return dict(profile, drt_gcell_pitch_um=profile["top_drt_gcell_pitch_um"])
    return profile


def drt_grid_pitch(merged, profile):
    if "drt_gcell_pitch_um" in profile:
        scaled = Decimal(str(profile["drt_gcell_pitch_um"])) * merged["dbu"]
        require(scaled.is_finite() and scaled > 0 and scaled == scaled.to_integral_value(),
                "DRT GCell pitch must be a positive integer number of database units")
        return int(scaled)
    pitch = merged["layers"][1]["pitch"] * profile["drt_gcell_track_count"]
    require(isinstance(pitch,int) and pitch > 0, "Invalid DRT GCell pitch")
    return pitch


def drt_view_profile(merged, metadata, view):
    """Select each die's DRT grid independently, then resolve a shared stack grid."""
    profile, overrides = metadata["profile"], metadata.get("drt_grid_overrides")
    if view is not None:
        return die_grid_profile(profile, view, overrides)
    return min((die_grid_profile(profile, i, overrides) for i in (0, 1)),
               key=lambda p: drt_grid_pitch(merged, p))


def drt_grid_bounds(merged, profile, box, *, split=False):
    """Snap to a separate uniform DRT grid, never infer it from guide widths."""
    pitch = drt_grid_pitch(merged,profile)
    die = merged["die_region"]
    result = []
    for lo,hi,origin,limit in ((box[0],box[1],die[0],die[1]),(box[2],box[3],die[2],die[3])):
        start = origin + max(0,(lo-origin)//pitch)*pitch
        end = origin + max((start-origin)//pitch+1,math.ceil((hi-origin)/pitch))*pitch
        if split:
            # TritonRoute counts full tiles and extends the last one to the die edge.
            last = origin + ((limit-origin)//pitch - 1)*pitch
            require(last >= origin and lo < limit and hi > origin, "Guide outside the physical die")
            start = min(start, last)
            if end > last:
                end = limit
        result.extend([start,min(end,limit)])
    require(result[0]<result[1] and result[2]<result[3], "Guide outside the physical die")
    return result


def materialize(request):
    import odb
    from stack_input import (MASTER, PIN_NAMES, PORT_PREFIX, check_split_hbts, check_stack_hbts,
                             place_stack_hbts, stack_instances, stack_layers, stack_net_name, write_hbt_lef)
    work = Path(request["work_dir"])
    metadata, merged = read_json(work/"adapter.json"), read_json(work/"merged_design.json")
    grt_engine = request.get("grt_engine", "f3dgr")
    mode = request.get("drt_mode", "split")
    require(mode in ("split", "stack"), "Unknown DRT mode")
    stack = mode == "stack"
    plan = read_json(request["route_plan"])
    routed = read_json(request["routed_design"])
    validate_grt_source(plan, grt_engine)
    owners = validate_plan(metadata, merged, plan, routed)
    write_json(work/"validated_plan.json", plan)
    original_net_names = {n["name"] for n in merged["nets"]}
    profile = metadata["profile"]
    lefs = list(metadata["lefs"])
    manifest = {"drt_mode": mode, "terminal_owners": owners, "dies": ["bottom", "top"], "grt_engine": grt_engine,
                "guides_materialized": True}
    bottom, top = stack_layers(profile)
    if stack:
        manifest.update(hbt_master=MASTER, hbt_instances=stack_instances(metadata, plan))
        (work/"stack").mkdir(parents=True, exist_ok=True)
        lef = (work/"stack"/"hbt.lef").resolve()
        write_hbt_lef(lef, metadata)
        lefs.append(str(lef))
    else:
        manifest["hbt_ports"] = stack_instances(metadata, plan, split=True)
    views = [(None, work/"stack")] if stack else [(0, work/"dies"/"bottom"), (1, work/"dies"/"top")]
    manifest["drt_grid_pitch_dbu"] = {}
    for view, die_dir in views:
        grid_profile = drt_view_profile(merged, metadata, view)
        die_dir.mkdir(parents=True, exist_ok=True)
        db, block = read_database(lefs, metadata["input_def"])
        tech = db.getTech()
        if not stack:
            require(not any(t.getName().startswith(PORT_PREFIX) for t in block.getBTerms()),
                    "HBT port name collision with original IO")
        for net in list(block.getNets()):
            if net.getName() in original_net_names:
                if net.getWire():
                    odb.dbWire.destroy(net.getWire())
                for pin in list(net.getITerms())+list(net.getBTerms()):
                    pin.disconnect()
                odb.dbNet.destroy(net)
        if stack:
            place_stack_hbts(db, block, manifest["hbt_instances"])
        else:
            for inst in list(block.getInsts()):
                if metadata["instances"][inst.getName()]["die"] != view:
                    odb.dbInst.destroy(inst)
            for bterm in list(block.getBTerms()):
                if not is_supply(bterm):
                    shapes = bterm_shapes(bterm, {n:i for i,n in enumerate(metadata["layer_names"])})
                    if die_for_shapes(shapes, merged["boundary"], bterm.getName()) != view:
                        odb.dbBTerm.destroy(bterm)
        guides = []
        for parent in plan["parents"]:
            for subnet in parent["subnets"]:
                die = subnet["die"]
                if not stack and die != view:
                    continue
                depth = len(profile.get("bottom_access_stack", [])) if die == 0 else 0
                net_name = stack_net_name(subnet) if stack else subnet["name"]
                require(block.findNet(net_name) is None, f"F3DGR subnet collides with an existing net: {net_name}")
                net = odb.dbNet.create(block, net_name)
                properties = metadata.get("net_properties",{}).get(parent["name"],{})
                net.setSigType(properties.get("sig_type","SIGNAL"))
                if properties.get("ndr"):
                    rule = block.findNonDefaultRule(properties["ndr"]) or tech.findNonDefaultRule(properties["ndr"])
                    require(rule is not None, "Original nondefault routing rule disappeared")
                    net.setNonDefaultRule(rule)
                guide_boxes = set()
                def add_guide(layer_index, box):
                    require(isinstance(layer_index,int) and 0 <= layer_index < len(metadata["layer_names"]),
                            "Guide references an invalid layer index")
                    if layer_index == merged["boundary"]:
                        layer_index += -1 if die == 0 else 1
                    require((layer_index < merged["boundary"]) == (die == 0), "Guide crosses die boundary")
                    if depth:
                        layer_index = min(layer_index, merged["boundary"]-1-depth)
                    b = drt_grid_bounds(merged,grid_profile,box,split=not stack)
                    guide_boxes.add((layer_index,*b))
                for guide in subnet["guides"]:
                    add_guide(guide["layer"], guide["bounds"])
                for instance,index in subnet["pins"]:
                    if index != -1:
                        ref = metadata["pins"][f"{instance}:{index}"]
                        pin = block.findInst(ref["inst"]).findITerm(ref["pin"]) if ref["kind"] == "iterm" else block.findBTerm(ref["name"])
                        require(pin is not None, "Original pin missing during die materialization")
                        pin.connect(net)
                        for shape in physical_pin_shapes(merged, [instance,index]):
                            require(not depth or shape["layer"] < merged["boundary"]-depth,
                                    "Original pin on reserved HBT access layer")
                            add_guide(shape["layer"],shape["bounds"])
                            if shape["layer"] == 0:
                                add_guide(1,shape["bounds"])
                            elif shape["layer"] == len(merged["layers"])-1:
                                add_guide(shape["layer"]-1,shape["bounds"])
                    elif stack:
                        entry = manifest["hbt_instances"][str(instance)]
                        pin_name = PIN_NAMES[die]
                        block.findInst(entry["name"]).findITerm(pin_name).connect(net)
                        landing = entry["pins"][pin_name]
                        layer_index = metadata["layer_names"].index(landing["layer"])
                        for box in landing["boxes"]:
                            add_guide(layer_index, box)
                    else:
                        entry = manifest["hbt_ports"][str(instance)]
                        name = entry["name"]
                        require(block.findBTerm(name) is None, "HBT port name collision")
                        bterm = odb.dbBTerm.create(net,name)
                        bterm.setIoType("INOUT")
                        bpin = odb.dbBPin.create(bterm)
                        bpin.setPlacementStatus("FIRM")
                        landing = entry["pins"][PIN_NAMES[die]]
                        layer_index = metadata["layer_names"].index(landing["layer"])
                        layer = tech.findLayer(landing["layer"])
                        for b in landing["boxes"]:
                            odb.dbBox.create(bpin, layer, b[0], b[2], b[1], b[3])
                            add_guide(layer_index, b)
                guides.append(net_name+"\n(\n"+"".join(
                    f"{xl} {yl} {xh} {yh} {metadata['layer_names'][layer]}\n"
                    for layer,xl,xh,yl,yh in sorted(guide_boxes))+ ")\n")
        # Opposite-die disconnected one-pin nets and ports are private to that
        # view; supply shapes remain as fixed obstacles on their actual layers.
        if not stack:
            for net in list(block.getNets()):
                if not is_supply(net) and not list(net.getITerms()) and not list(net.getBTerms()):
                    odb.dbNet.destroy(net)
        grid = block.getGCellGrid() or odb.dbGCellGrid.create(block)
        grid.resetGrid()
        pitch = drt_grid_pitch(merged,grid_profile)
        manifest["drt_grid_pitch_dbu"][die_dir.name] = pitch
        for axis,lo,hi in (("X",merged["die_region"][0],merged["die_region"][1]),
                           ("Y",merged["die_region"][2],merged["die_region"][3])):
            count = math.ceil((hi-lo)/pitch)+1 if stack else (hi-lo)//pitch
            require(count > 0, f"DRT GCell pitch exceeds the {axis} die span")
            getattr(grid,"addGridPattern"+axis)(lo,count,pitch)
        odb.write_def(block,str(die_dir/"input.def"))
        (die_dir/"route.guide").write_text("".join(guides))
        if stack:
            layer_names = bottom + top
            check_stack_hbts(block, metadata, plan, manifest)
        else:
            check_split_hbts(block, metadata, plan, manifest, view)
            layer_names = (bottom, top)[view]
        configuration = ["set f3dgr_lefs [list "+" ".join(tcl_word(p) for p in lefs)+"]",
                         "set f3dgr_grt_engine "+tcl_word(grt_engine),
                         "set f3dgr_allowed_layers [list "+" ".join(tcl_word(p) for p in layer_names)+"]",
                         "set f3dgr_min_layer "+tcl_word(layer_names[1] if stack or view == 0 else layer_names[0]),
                         "set f3dgr_max_layer "+tcl_word(layer_names[-1] if view == 0 else layer_names[-2]),
                         "set f3dgr_pin_min_layer "+tcl_word(layer_names[0]),
                         "set f3dgr_pin_max_layer "+tcl_word(layer_names[-1])]
        if not stack:
            configuration.append("set f3dgr_split 1")
        if stack or request.get("isolate"):
            configuration.append("set f3dgr_stack_barrier "+tcl_word(bottom[-1]+","+top[0]))
        (die_dir/"config.tcl").write_text("\n".join(configuration)+"\n")
    write_json(work/"materialization.json", manifest)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--request", default=os.environ.get("F3DGR_ADAPTER_REQUEST"))
    args = parser.parse_args() if "F3DGR_ADAPTER_REQUEST" not in os.environ else parser.parse_args([])
    require(args.request, "Set F3DGR_ADAPTER_REQUEST to an adapter request JSON")
    request = read_json(args.request)
    if request["command"] == "export":
        export(request)
    elif request["command"] == "materialize":
        materialize(request)
    elif request["command"] == "assemble":
        from assemble import assemble
        assemble(request)
    else:
        raise ContractError(f"Unknown adapter command: {request['command']}")


if __name__ == "__main__":
    main()
