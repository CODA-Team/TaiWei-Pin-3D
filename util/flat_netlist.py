"""Read the flat, named-pin structural Verilog emitted by TaiWei.

This reader deliberately rejects behavioral logic and unsupported expressions.
It compares actual endpoints even when the top ports use bus syntax or aliases.
"""

from __future__ import annotations

import re

_ID = r"(?:\\\S+|[a-zA-Z_$][a-zA-Z0-9_$]*)"
_HEADER = re.compile(rf"module\s+({_ID})\s*\((.*)\)", re.S)
_CELL = re.compile(rf"({_ID})\s+({_ID})\s*\((.*)\)", re.S)
_PIN = re.compile(rf"\s*\.({_ID})\s*\(([^()]*)\)\s*(,|$)")
_DECL = re.compile(r"(input|inout|output|wire)\s+(?:wire\s+)?(?:\[\s*(\d+)\s*:\s*(\d+)\s*\])?\s*(.+)", re.S)
_SIGNAL = re.compile(rf"({_ID})(?:\s*\[\s*(\d+)\s*\])?")


def _identifier(text):
    return text.lstrip("\\")


def _bits(value, vectors):
    value = value.strip()
    if value.startswith("{") and value.endswith("}"):
        return [bit for elem in value[1:-1].split(",") for bit in _bits(elem, vectors)]
    m = _SIGNAL.fullmatch(value)
    if not m:
        raise ValueError(f"Unsupported structural net expression: {value[:100]}")
    name = _identifier(m[1])
    if m[2] is not None:
        return [f"{name}[{m[2]}]"]
    return vectors.get(name, [name])


def _declare(match, vectors, ports):
    kind, left, right, names = match.groups()
    for token in names.split(","):
        token = token.strip()
        if not re.fullmatch(_ID, token):
            raise ValueError(f"Invalid Verilog declaration: {token[:100]}")
        name = _identifier(token)
        bits = [name]
        if left is not None:
            start, end = int(left), int(right)
            step = 1 if start <= end else -1
            bits = [f"{name}[{i}]" for i in range(start, end + step, step)]
            vectors[name] = bits
        if kind != "wire":
            for bit in bits:
                if bit in ports:
                    raise ValueError(f"Duplicate Verilog port: {bit}")
                ports[bit] = kind.upper()


def read_verilog(text):
    """Return top, expanded port directions, masters and pin-to-net map."""
    text = re.sub(r"/\*.*?\*/|//[^\n]*", " ", text, flags=re.S)
    statements = text.strip().split(";")
    if len(statements) < 3 or statements.pop().strip() != "endmodule":
        raise ValueError("Expected a complete flat structural Verilog module")
    header = _HEADER.fullmatch(statements[0].strip())
    if not header:
        raise ValueError("Expected one Verilog module with a named port list")
    ports, vectors, masters, pins, aliases = {}, {}, {}, {}, {}
    header_names = []
    # Accept both ANSI and traditional declarations.
    previous = ""
    for item in header[2].split(","):
        item = item.strip()
        decl = _DECL.fullmatch(item)
        if decl:
            previous = item[:decl.start(4)]
        elif previous:
            decl = _DECL.fullmatch(previous + item)
        if decl:
            _declare(decl, vectors, ports)
            item = decl[4]
        header_names.append(_identifier(item.strip()))

    for statement in statements[1:]:
        stmt = statement.strip()
        decl = _DECL.fullmatch(stmt)
        if decl:
            _declare(decl, vectors, ports)
            continue
        if re.match(r"assign\s", stmt):
            left, sep, right = stmt[6:].partition("=")
            lhs, rhs = _bits(left, vectors), _bits(right, vectors)
            if not sep or len(lhs) != len(rhs):
                raise ValueError(f"Invalid Verilog alias: {stmt[:100]}")
            for dest, src in zip(lhs, rhs):
                if dest in aliases:
                    raise ValueError(f"Duplicate assignment to {dest}")
                aliases[dest] = src
            continue
        cell = _CELL.fullmatch(stmt)
        if not cell:
            raise ValueError(f"Unsupported structural Verilog: {stmt[:100]}")
        master, instance = map(_identifier, cell.group(1, 2))
        if instance in masters:
            raise ValueError(f"Duplicate Verilog instance: {instance}")
        masters[instance] = master
        pos, seen = 0, set()
        body = cell[3].strip()
        while pos < len(body):
            match = _PIN.match(body, pos)
            if not match:
                raise ValueError(f"Expected named pin on {instance}: {body[pos:pos+80]}")
            pos = match.end()
            pin = _identifier(match[1])
            if pin in seen:
                raise ValueError(f"Duplicate Verilog pin {instance}/{pin}")
            seen.add(pin)
            if not match[2].strip():
                continue
            bits = _bits(match[2], vectors)
            # TaiWei SRAM views use descending, zero-based data/address buses.
            for i, net in enumerate(reversed(bits)):
                name = pin if len(bits) == 1 else f"{pin}[{i}]"
                pins[instance, name] = net

    expanded = [bit for name in header_names for bit in vectors.get(name, [name])]
    if set(expanded) != ports.keys() or len(expanded) != len(ports):
        raise ValueError("Verilog header and port declarations disagree")
    pins.update({("PIN", name): name for name in ports})
    for dest in aliases:
        source, seen = dest, set()
        while source in aliases:
            if source in seen:
                raise ValueError(f"Combinational alias loop at {source}")
            seen.add(source)
            source = aliases[source]
        aliases[dest] = source
    if aliases:
        for endpoint, net in pins.items():
            pins[endpoint] = aliases.get(net, net)
    return _identifier(header[1]), ports, masters, pins
