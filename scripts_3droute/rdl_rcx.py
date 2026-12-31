"""Build the experimental heterogeneous M10 / HBM_B / HBM_T / M6_m RCX deck.

The 32 nm HBM wire tables come from ASAP7 3D. Coupling across the new
Nangate45/ASAP7 interface uses proxy environments, not field-solver data.
Use for flow experiments only. Absolute RC and timing need a calibrated deck.
"""

from pathlib import Path


_ASAP7 = (Path(__file__).resolve().parents[1] / "platforms" / "asap7_3D"
          / "asap7_3D.rcx_patterns.rules")
_END = "END DensityModel 0\n"


def _header(n):
    return ("Extraction Rules for OpenRCX\n\nDIAGMODEL ON\n\n"
            f"LayerCount {n}\nDensityRate 1  0\n\nDensityModel 0\n\n")


def _sections(n):
    """OpenRCX reads these sections in order, including empty width tables."""
    for m in range(1, n + 1):
        for family in ("RESOVER", "OVER", "UNDER", "DIAGUNDER"):
            yield m, family
            others = range(m) if family.endswith("OVER") else range(m + 1, n + 1)
            for other in others:
                yield m, family, other
        if 1 < m < n:
            yield m, "OVERUNDER"
            for lower in range(1, m):
                for upper in range(m + 1, n + 1):
                    yield m, "OVER", lower, "UNDER", upper


def _name(key):
    return "Metal " + " ".join(map(str, key))


def _read(path, n):
    """Accept the single-density, single-width format of the two source decks."""
    text = path.read_text()
    if not text.startswith(_header(n)) or not text.endswith(_END):
        raise ValueError(f"{path}: expected a complete {n}-layer RCX deck")
    parts = text[:-len(_END)].split("Metal ")[1:]
    keys = list(_sections(n))
    if len(parts) != len(keys):
        raise ValueError(f"{path}: expected {len(keys)} metal sections, got {len(parts)}")
    tables = {}
    for key, part in zip(keys, parts):
        label, _, body = part.partition("\n")
        if "Metal " + label != _name(key):
            raise ValueError(f"{path}: expected {_name(key)}, got Metal {label}")
        rows = body.strip().splitlines()
        if len(key) == 2:
            count = int(not (key[0] == n and key[1].endswith("UNDER")))
            valid = len(rows) == 1 and rows[0].startswith(f"WIDTH Table {count} entries:")
        else:
            valid = (len(rows) >= 2 and rows[-1] == "END DIST"
                     and rows[0].startswith(f"DIST count {len(rows) - 2} width "))
        if not valid:
            raise ValueError(f"{path}: invalid table for {_name(key)}")
        tables[key] = body
    return tables


def _table(key, original, asap7):
    if key[0] >= 11 and (11 in key or 12 in key):
        # HBM_B/T and the six Top metals line up with ASAP7 3D levels 8..15.
        # Approximate the lower environment by distance below HBM_B, clamping
        # to ASAP7 M1 for distant metals. Keep level 0 (substrate) distinct.
        donor = tuple(max(1, x - 3) if isinstance(x, int) and x else x for x in key)
        return asap7[donor]
    # Preserve all pre-existing combinations. For a Bottom wire with a new
    # upper neighbour, use the old first 32 nm neighbour (M6_m, level 11).
    source = tuple(max(11, x - 2) if isinstance(x, int) and x > 10 else x for x in key)
    return original[source]


def generate(source_rule_path: Path, target_rule_path: Path, donor_rule_path: Path = _ASAP7):
    """Insert HBM_B/T at levels 11/12, moving the original Top to 13..18."""
    source, target, donor = map(Path, (source_rule_path, target_rule_path, donor_rule_path))
    if target.resolve() in (source.resolve(), donor.resolve()):
        raise ValueError("RDL output must be separate from both input decks")
    original = _read(source, 16)
    asap7 = _read(donor, 15)
    for m in range(8, 16):
        expected = "0.032" if m < 10 else original[m + 1, "OVER"].split()[-1]
        if asap7[m, "OVER"].split()[-1] != expected:
            raise ValueError(f"{donor}: incompatible ASAP7 metal {m} width")
    body = "".join(f"{_name(key)}\n{_table(key, original, asap7)}" for key in _sections(18))
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(_header(18) + body + _END)
