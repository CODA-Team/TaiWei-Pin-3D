"""Fixed HBT terminals for full-stack and split detailed routing.

The stack view has one instance with two routing pins. Split views have a
port on each die. The real via is installed only when restoring parent nets.
"""
from decimal import Decimal
import math

from contract import bounds, require


MASTER = "__PIN3D_STACK_HBT"
PIN_NAMES = ("BOT", "TOP")
PORT_PREFIX = "__F3DGR_HBT_"


def stack_net_name(subnet):
    """Per-die F3DGR names can coincide, even for opposite halves of one net."""
    require(subnet["die"] in (0, 1), "Unknown stack subnet die")
    return ("__PIN3D_B_", "__PIN3D_T_")[subnet["die"]] + subnet["name"]


def stack_layers(profile):
    depth = len(profile.get("bottom_access_stack", []))
    bottom = profile["bottom_layers"]
    top = profile["top_layers"]
    require(len(bottom) >= depth + 2 and len(top) >= 2, "Empty stack routing range")
    return bottom[:len(bottom)-depth], top


def stack_landing_pads(tech, profile, via_boxes, dbu):
    """Size real metal for a direct via-to-via access with no escaping wire.

    An ITerm or BTerm can satisfy the router even when the bare LEF via
    enclosure would fail minimum area after removing the temporary pin.
    """
    bottom, top = stack_layers(profile)
    pads = {}
    for name in (bottom[-1], top[0]):
        layer = tech.findLayer(name)
        boxes = [b for n, b in via_boxes if n == name]
        minimum = math.ceil(layer.getArea() * dbu * dbu)
        if any((xh-xl)*(yh-yl) >= minimum for xl, xh, yl, yh in boxes):
            continue
        width = layer.getWidth()
        grid = tech.getManufacturingGrid() or 1
        horizontal = str(layer.getDirection()) == "HORIZONTAL"
        require(width > 0 and width % (2*grid) == 0,
                f"Cannot center a legal default-width HBT landing on {name}")
        half = math.ceil(minimum / (2*width*grid)) * grid
        dx, dy = (half, width//2) if horizontal else (width//2, half)
        require(len(boxes) == 1 and all(-dx <= a < b <= dx and -dy <= c < d <= dy
                                        for a, b, c, d in boxes),
                f"Unsupported minimum-area HBT enclosure on {name}")
        pads[name] = [-dx, dx, -dy, dy]
    return pads


def _landings(metadata):
    """Use the same local metal rectangles as the split-die BTerms."""
    bottom, top = stack_layers(metadata["profile"])
    landings = {}
    for pin, layer in zip(PIN_NAMES, (bottom[-1], top[0])):
        boxes = [b for name, b in metadata["via_boxes"] if name == layer]
        if layer in metadata.get("stack_landing_pads", {}):
            boxes = [metadata["stack_landing_pads"][layer]]
        require(boxes and all(b[0] < b[1] and b[2] < b[3] for b in boxes),
                f"Missing or empty HBT landing on {layer}")
        landings[pin] = (layer, boxes)
    boxes = [b for _, shapes in landings.values() for b in shapes]
    extent = [min(b[0] for b in boxes), max(b[1] for b in boxes),
              min(b[2] for b in boxes), max(b[3] for b in boxes)]
    return landings, extent


def write_hbt_lef(path, metadata):
    """One obstruction-free macro with an origin at the pin envelope's corner."""
    landings, (xl, xh, yl, yh) = _landings(metadata)
    dbu = metadata["dbu"]

    def um(value):
        return format(Decimal(value) / dbu, "f")

    lines = ["VERSION 5.8 ;", f"MACRO {MASTER}", "  CLASS BLOCK ;",
             "  ORIGIN 0 0 ;", f"  SIZE {um(xh-xl)} BY {um(yh-yl)} ;"]
    for pin, (layer, boxes) in landings.items():
        lines.extend([f"  PIN {pin}", "    DIRECTION INOUT ;", "    USE SIGNAL ;",
                      "    PORT", f"      LAYER {layer} ;"])
        for a, b, c, d in boxes:
            lines.append(f"        RECT {um(a-xl)} {um(c-yl)} {um(b-xl)} {um(d-yl)} ;")
        lines.extend(["    END", f"  END {pin}"])
    lines.extend([f"END {MASTER}", "END LIBRARY"])
    path.write_text("\n".join(lines) + "\n")


def stack_instances(metadata, plan, *, split=False):
    """Derive the expected placed geometry and connectivity from the GR plan."""
    landings, (xl, _, yl, _) = _landings(metadata)
    result = {}
    for terminal in plan["terminals"]:
        key = str(terminal["id"])
        x, y = terminal["position"]
        require(key not in result, "Duplicate HBT in stack plan")
        if split:
            result[key] = {"name": PORT_PREFIX + key, "position": [x, y], "pins": {}}
        else:
            result[key] = {"name": f"{MASTER}_{key}", "position": [x, y],
                           "origin": [x+xl, y+yl], "pins": {}}
    names = set()
    for parent in plan["parents"]:
        for subnet in parent["subnets"]:
            net = subnet["name"] if split else stack_net_name(subnet)
            key = (subnet["die"], net)
            require(key not in names, f"Duplicate physical stack subnet {net}")
            names.add(key)
            pin = PIN_NAMES[subnet["die"]]
            layer, boxes = landings[pin]
            for tid, index in subnet["pins"]:
                if index != -1:
                    continue
                instance = result[str(tid)]
                require(pin not in instance["pins"], f"Multiple connections to HBT {tid}/{pin}")
                x, y = instance["position"]
                instance["pins"][pin] = {
                    "net": net, "layer": layer,
                    "boxes": [[a+x, b+x, c+y, d+y] for a, b, c, d in boxes]}
    require(all(set(i["pins"]) == set(PIN_NAMES) for i in result.values()),
            "Each stack HBT must connect both dies")
    return result


def place_stack_hbts(db, block, instances):
    import odb
    masters = list(filter(None, (lib.findMaster(MASTER) for lib in db.getLibs())))
    require(len(masters) == 1, "Missing or ambiguous stack HBT master")
    for entry in instances.values():
        name = entry["name"]
        require(not block.findInst(name), f"HBT instance name collision: {name}")
        inst = odb.dbInst.create(block, masters[0], name)
        inst.setLocation(*entry["origin"])
        inst.setPlacementStatus("FIRM")


def _check_owners(plan, materialization):
    owners = {str(tid): parent["index"] for parent in plan["parents"]
              for subnet in parent["subnets"] for tid, index in subnet["pins"] if index == -1}
    # JSON encodes integer keys as strings on the round trip.
    require({str(k): v for k, v in materialization["terminal_owners"].items()} == owners,
            "HBT parent net changed")


def check_split_hbts(block, metadata, plan, materialization, die):
    """Match fixed BTerms to the selected physical landing on this die."""
    _check_owners(plan, materialization)
    ports = stack_instances(metadata, plan, split=True)
    require(materialization.get("hbt_ports") == ports, "Split HBT manifest changed")
    terms = {b.getName(): b for b in block.getBTerms() if b.getName().startswith(PORT_PREFIX)}
    require(set(terms) == {h["name"] for h in ports.values()}, "Missing or unexpected split HBT")
    for entry in ports.values():
        name = entry["name"]
        term = terms[name]
        expected = entry["pins"][PIN_NAMES[die]]
        require(str(term.getIoType()) == "INOUT" and term.getNet()
                and term.getNet().getName() == expected["net"], f"HBT connectivity changed at {name}")
        pins = list(term.getBPins())
        require(len(pins) == 1 and str(pins[0].getPlacementStatus()) == "FIRM",
                f"Missing or unfixed HBT pin {name}")
        shapes = [(b.getTechLayer().getName(), bounds(b)) for b in pins[0].getBoxes()]
        require(sorted(shapes) == sorted((expected["layer"], b) for b in expected["boxes"]),
                f"HBT geometry changed at {name}")


def check_stack_hbts(block, metadata, plan, materialization):
    """Check against the independent plan both before and after detailed routing."""
    instances = stack_instances(metadata, plan)
    _check_owners(plan, materialization)
    require(materialization.get("hbt_master") == MASTER and
            materialization.get("hbt_instances") == instances, "Stack HBT manifest changed")
    actual = {inst.getName() for inst in block.getInsts() if inst.getMaster().getName() == MASTER}
    require(actual == {i["name"] for i in instances.values()}, "Missing or unexpected stack HBT")
    for entry in instances.values():
        name = entry["name"]
        inst = block.findInst(name)
        require(str(inst.getPlacementStatus()) == "FIRM" and str(inst.getOrient()) == "R0"
                and list(inst.getOrigin()) == entry["origin"], f"Moved or unfixed HBT {name}")
        require(len(list(inst.getITerms())) == 2, f"Unexpected pin count on HBT {name}")
        for pin, expected in entry["pins"].items():
            term = inst.findITerm(pin)
            require(term and term.getNet() and term.getNet().getName() == expected["net"],
                    f"HBT connectivity changed at {name}/{pin}")
            shapes = [(layer.getName(), bounds(rect)) for layer, rect in term.getGeometries()]
            require(sorted(shapes) == sorted((expected["layer"], b) for b in expected["boxes"]),
                    f"HBT geometry changed at {name}/{pin}")
