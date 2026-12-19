"""Preserve the function of a Yosys cell when changing its physical tier."""

from yosys_json_toolkit import BitAllocator, add_cell, add_netname


def restore_output_polarity(module, mapping, target, conversions):
    """Apply after renaming ports. A native tier round trip needs no inverter."""
    serial = 0
    bits = None
    for name, base, source in conversions:
        entry = mapping["cells"][base]
        view = entry[target]
        original = entry[source].get("inverted_outputs", ()) if source in ("bottom", "upper") else ()
        changed = set(original) ^ set(view.get("inverted_outputs", ()))
        for pin in sorted(changed):
            port = view["pin_map"][pin]
            cell = module.cells[name]
            net = cell.connections.get(port)
            if not net:
                continue
            if len(net) != 1 or cell.port_directions.get(port, "output") != "output":
                raise ValueError("Expected a scalar output on {}/{}".format(name, port))
            if bits is None:
                bits = BitAllocator.after(module)
                spec = mapping["output_inverter"]
                inv = mapping["cells"][spec["cell"]][target]
                a = inv["pin_map"][spec["input"]]
                y = inv["pin_map"][spec["output"]]

            while True:
                serial += 1
                stem = "PIN3D_inv_{}".format(serial)
                if all(key not in module.cells and key not in module.netnames
                       for key in (stem, stem + "_net")):
                    break
            internal = [bits.allocate_one()]
            add_netname(module, stem + "_net", internal)
            cell.connections[port] = internal
            add_cell(module, stem, inv["macro"], {a: internal, y: net},
                     port_directions={a: "input", y: "output"})
