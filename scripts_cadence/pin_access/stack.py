"""Reverse Z for an Innovus access view; never use that view for extraction."""

from decimal import Decimal
import re


LAYER = re.compile(r"(?ms)^LAYER[ \t]+(\S+)[ \t]*\n\s*TYPE\s+(ROUTING|CUT)\s*;.*?^END[ \t]+\1[ \t]*$")
HEIGHT = re.compile(r"(?m)^(\s*HEIGHT\s+)([\d.]+)(\s*;)")
THICKNESS = re.compile(r"(?m)^\s*THICKNESS\s+([\d.]+)\s*;")
SIDE = {"ABOVE": "BELOW", "BELOW": "ABOVE", "FROMABOVE": "FROMBELOW", "FROMBELOW": "FROMABOVE"}
LIMIT = re.compile(r"(\bMAXVIASTACK\s+\d+\s+(?:NOSINGLE\s+)?RANGE\s+)(\S+)\s+([^;\s]+)")
TABLE = re.compile(r'PROPERTY\s+LEF58_SPACINGTABLE\s+"\s*SPACINGTABLE\s+LAYER\s+(\S+)\s+'
                   r'PRL\s+-?[\d.]+\s+CUTCLASS\s+([^;"]+);\s*"\s*;')


def require(ok, message):
    if not ok:
        raise ValueError(message)


def cut_tables(stack):
    """An inter-cut table must reference the cut already declared in the new order."""
    bodies = {}
    pending = {}
    cuts = {block[1] for block in stack if block[2] == "CUT"}
    for block in stack:
        owner = block[1]

        def move(match):
            other = match[1]
            require(owner in cuts and other in cuts and other in bodies,
                    f"Invalid cut table on {owner} referencing {other}")
            # Support square tables with identical cut classes and symmetric
            # spacing pairs. Do not guess how to transpose other table formats.
            lines = [line.split() for line in match[2].splitlines() if line.strip()]
            require(lines, f"Empty cut table on {owner}")
            cols, *rows = lines
            require(len(set(cols)) == len(cols) and [row[0] for row in rows] == cols and
                    all(len(row) == 1 + 2 * len(cols) for row in rows),
                    f"Unsupported cut table shape on {owner}")
            for i, row in enumerate(rows):
                for j in range(i):
                    require(row[1+2*j:3+2*j] == rows[j][1+2*i:3+2*i],
                            f"Asymmetric cut table on {owner}")
            pos = match.start(1) - match.start()
            pending.setdefault(other, []).append(match[0][:pos] + owner + match[0][pos+len(other):])
            return ""

        bodies[owner] = TABLE.sub(move, block[0])
        require(not re.search(r"\bSPACINGTABLE\s+LAYER\b", bodies[owner]),
                f"Unsupported inter-layer spacing table on {owner}")
    for owner, tables in pending.items():
        pos = bodies[owner].rindex("\nEND")
        bodies[owner] = bodies[owner][:pos] + "\n  " + "\n  ".join(tables) + bodies[owner][pos:]
    return bodies


def reverse_lef(source, height_reference="stack"):
    """Reverse physical Z, not XY. Named VIA/VIARULE geometry stays on its metal."""
    require(height_reference in ("die", "stack"), "Unknown height_reference")
    stack = list(LAYER.finditer(source))
    require(len(stack) == len(re.findall(r"(?m)^\s*TYPE\s+(?:ROUTING|CUT)\s*;", source)),
            "Unrecognized routing or cut layer declaration")
    # A contact cut outside the routing stack is not an inter-metal via.
    if stack and stack[0][2] == "CUT":
        boundary = stack.pop(0)
        require(not re.search(r"\bLAYER\s+" + re.escape(boundary[1]) + r"\s*;", source[boundary.end():]),
                "A via uses the boundary cut")
    require(len(stack) >= 3 and len(stack) % 2 == 1 and
            all(m[2] == ("CUT" if i % 2 else "ROUTING") for i, m in enumerate(stack)),
            "Expected alternating metal and cut layers")
    require(len({m[1] for m in stack}) == len(stack) and
            not any(source[a.end():b.start()].strip() for a, b in zip(stack, stack[1:])),
            "Expected one contiguous routing stack")
    metals = {m[1] for m in stack[::2]}

    def limit(match):
        require(match[2] in metals and match[3] in metals, "Unknown MAXVIASTACK endpoint")
        return match[1] + match[3] + " " + match[2]

    header, n1 = LIMIT.subn(limit, source[:stack[0].start()])
    footer, n2 = LIMIT.subn(limit, source[stack[-1].end():])
    require(len(re.findall(r"\bMAXVIASTACK\s+\d+[^;]*\bRANGE\b", source)) == n1 + n2,
            "Unsupported MAXVIASTACK range")
    # For absolute Z, reflect the entire slab rather than only its bottom face.
    # Die-local heights are already measured from their respective substrates.
    heights = {}
    if height_reference == "stack":
        for block in stack[::2]:
            height = HEIGHT.search(block[0])
            if height:
                thick = THICKNESS.search(block[0])
                require(thick, f"Missing THICKNESS on {block[1]}")
                heights[block[1]] = Decimal(height[2]), Decimal(thick[1])
    if heights:
        require(heights.keys() == metals, "Incomplete stack heights")
        slabs = list(heights.values())
        require(all(a + t <= b for (a, t), (b, _) in zip(slabs, slabs[1:])), "Nonmonotone stack heights")
        span = slabs[0][0] + sum(slabs[-1])
    bodies = cut_tables(stack)
    out = []
    for layer in reversed(stack):
        body = re.sub(r"\b(?:ABOVE|BELOW|FROMABOVE|FROMBELOW)\b", lambda m: SIDE[m[0]], bodies[layer[1]])
        if layer[1] in heights:
            h, t = heights[layer[1]]
            body = HEIGHT.sub(lambda m: m[1] + format(span - h - t, 'f') + m[3], body)
        out.append(body)
    return header + "\n\n".join(out) + footer


def reverse_via(props, expected_cut=None):
    """Reverse positional DEF fields only. Explicit RECTs have named XY geometry."""
    match = re.search(r"(\+\s+LAYERS\s+)(\S+)\s+(\S+)\s+(\S+)", props)
    if not match:
        layers = set(re.findall(r"\+\s+RECT\s+(\S+)", props))
        require(len(layers) == 3 and (not expected_cut or expected_cut in layers) and
                set(re.findall(r"\+\s+(\w+)", props)) == {"RECT"}, "Unsupported explicit DEF via")
        return props
    require(not expected_cut or match[3] == expected_cut, f"Unexpected source cut: {match[3]}")
    require(len(re.findall(r"\+\s+VIARULE\b", props)) == 1 and len(re.findall(r"\+\s+LAYERS\b", props)) == 1
            and not re.search(r"\+\s+(?:RECT|PATTERN)\b", props), "Unsupported generated DEF via")
    props = props[:match.start(2)] + " ".join((match[4], match[3], match[2])) + props[match.end():]
    fields = r"(\+\s+(?:ENCLOSURE|OFFSET)\s+)(-?\d+)\s+(-?\d+)\s+(-?\d+)\s+(-?\d+)(?!\S)"
    props, count = re.subn(fields, r"\1\4 \5 \2 \3", props)
    require(count == len(re.findall(r"\+\s+(?:ENCLOSURE|OFFSET)\b", props)), "Malformed DEF via geometry")
    return props
