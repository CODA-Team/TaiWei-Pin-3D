"""Check a legalized joint-GR ECO against its immutable flat CTS checkpoint.

The live resizer exports repair_cells.tsv after verifying OpenSTA equivalence.
Check DEF against Verilog, contract verified buffer changes in either direction,
and compare driver identities at every surviving pin after resolving clones.
This is a restricted structural check, not general formal equivalence or DRC.
"""

from __future__ import annotations

from collections import Counter, defaultdict
import os
from pathlib import Path
import re
import shlex
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "util"))
from check_handoff import _ENDPOINT, _read, _records

if __package__:
    from .repair_logic import equivalent_inputs
else:
    from repair_logic import equivalent_inputs


def _require(ok, message):
    if not ok:
        raise ValueError(message)


def _manifest(path):
    _require(path.is_file() and not path.is_symlink(), "Missing repair_cells.tsv")
    edits = {kind: {} for kind in ("buffer", "remove", "resize", "clone")}
    pg, drivers = {}, set()
    for line_no, line in enumerate(path.read_text().splitlines(), 1):
        # OpenDB retains DEF escaping (e.g. bus brackets in instance names).
        # Normalize identically to util.check_handoff._read_def.
        kind, *fields = re.sub(r"\\(.)", r"\1", line).split("\t")
        size = {"buffer": 4, "remove": 4, "resize": 3, "clone": 2, "pg": 3, "driver": 2}.get(kind)
        _require(len(fields) == size and all(fields), f"Invalid repair manifest row {line_no}")
        inst, *args = fields
        if kind == "driver":
            _require(tuple(fields) not in drivers, f"Duplicate driver record for {inst}")
            drivers.add(tuple(fields))
        elif kind == "pg":
            key = (inst, args[0])
            _require(key not in pg, f"Duplicate PG record for {key}")
            pg[key] = args[1]
        else:
            _require(not any(inst in records for records in edits.values()), f"Duplicate repair record for {inst}")
            edits[kind][inst] = tuple(args)
    return edits, pg, drivers


# Only scalar combinational cells may be cloned or have inputs permuted.
# A flip-flop can change drive strength only with an identical state model.
_CELL = re.compile(r'(?m)^[ \t]*cell\s*\(\s*"?([^"()\s]+)"?\s*\)\s*\{')
_PIN = re.compile(r'\bpin\s*\(\s*"?([^"()\s]+)"?\s*\)\s*\{')
_DELIMITER = re.compile(r'/\*.*?\*/|//[^\n]*|"(?:[^"\\]|\\.)*"|[{}]', re.S)


def _body(text, start):
    depth = 1
    for token in _DELIMITER.finditer(text, start):
        if token[0] == "{":
            depth += 1
        elif token[0] == "}":
            depth -= 1
            if not depth:
                return text[start:token.start()]
    raise ValueError("Unterminated Liberty group")


def _function_signature(name, body):
    body = re.sub(r"/\*.*?\*/|//[^\n]*", "", body, flags=re.S)
    _require(not re.search(r"\b(ff_bank|latch|latch_bank|statetable|memory|bus|bundle|test_cell)\s*\("
                           r"|\bthree_state\s*:", body), f"Unsupported Liberty logic in {name}")
    ff = list(re.finditer(r"\bff\s*\(([^()]*)\)\s*\{", body))
    _require(len(ff) <= 1, f"Multiple state groups in {name}")
    state = ()
    if ff:
        spec = _body(body, ff[0].end())
        _require(all(re.search(rf"\b{field}\s*:", spec) for field in ("clocked_on", "next_state")),
                 f"Incomplete state group in {name}")
        state = (ff[0][1].strip(), " ".join(spec.split()))
    pins = {}
    for match in _PIN.finditer(body):
        pin, spec = match[1], _body(body, match.end())
        direction = re.findall(r"\bdirection\s*:\s*(\w+)\s*;", spec)
        fn = re.findall(r'\bfunction\s*:\s*"([^"]+)"\s*;', spec)
        _require(pin not in pins and direction in (["input"], ["output"])
                 and len(fn) == int(direction == ["output"]), f"Unknown pin function {name}/{pin}")
        # Liberty can spell AND with a space, so "A B" must not become "AB".
        pins[pin] = (direction[0], " ".join(fn[0].split()) if fn else "")
    _require(any(role == "output" and fn for role, fn in pins.values()),
             f"Missing Liberty function in {name}")
    return pins, state


def _signatures(names, required, lib_files):
    if not names:
        return {}
    if lib_files is None:
        lib_files = shlex.split(os.environ.get("SC_LIB") or os.environ.get("LIB_FILES", ""))
    if isinstance(lib_files, (str, Path)):
        lib_files = [lib_files]
    cells = {}
    for path in lib_files:
        text = Path(path).read_text()
        for match in _CELL.finditer(text):
            name = match[1]
            if name not in names:
                continue
            body = _body(text, match.end())
            try:
                signature = _function_signature(name, body)
            except ValueError:
                if name in required:
                    raise
                # Unchanged unsupported cells remain opaque, with every pin fixed.
                signature = None
            _require(cells.setdefault(name, signature) == signature,
                     f"Conflicting Liberty functions for {name}")
    if required - cells.keys():
        raise ValueError(f"Missing Liberty cells for repair: {sorted(required - cells.keys())[:5]}")
    return cells


def _upper(master):
    # _read has already rejected unknown master tier suffixes.
    return master.lower().endswith("_upper")


def _power(directory, design):
    """Read explicit PG endpoints omitted by the signal-only Verilog view."""
    text = re.sub(r"(?m)^[ \t]*#.*", "", (directory / "4_cts.def").read_text())
    text = re.sub(r"\\(.)", r"\1", text)
    supplies = dict(design.supplies)
    result = {}
    for name, data in _records(text, "NETS"):
        if name not in supplies:
            continue
        terms = re.split(r"(?:^|\s)\+\s", data, maxsplit=1)[0].strip()
        pos = 0
        while pos < len(terms):
            match = _ENDPOINT.match(terms, pos)
            _require(match, f"Malformed PG terminal on {name}")
            inst, pin = key = match.groups()
            _require(inst in design.masters and key not in result and key not in design.pins,
                     f"Invalid PG terminal {key}")
            prefix = "TOP" if _upper(design.masters[inst]) else "BOT"
            supply = "VDD" if supplies[name] == "POWER" else "VSS"
            _require(name == f"{prefix}_{supply}", f"PG domain mismatch at {key}")
            result[key] = name
            pos = match.end()
    return result


def _tiers(design, roots):
    masks = defaultdict(set)
    for (inst, pin), net in design.pins.items():
        if inst == "PIN":
            layers = design.io_locations.get(pin, ((),))[0]
            tiers = {layer.endswith("_m") or layer == "HBM_T" for layer in layers}
            _require(len(tiers) == 1, f"Missing or ambiguous IO layer for {pin}")
            upper = tiers.pop()
        else:
            _require(inst in design.masters, f"Missing master at {inst}/{pin}")
            upper = _upper(design.masters[inst])
        masks[roots[net] if roots else net].add(upper)
    return masks


def _roots(design, buffers, drivers=None):
    """Contract only certified buffers. Never merge two independent drivers."""
    loads = Counter(design.pins.values())
    parent, sources, inputs = {}, {}, set()
    for inst, (_, pin_in, pin_out) in buffers.items():
        a, z = (inst, pin_in), (inst, pin_out)
        _require(a in design.pins and z in design.pins, f"Missing buffer terminal on {inst}")
        src, dst = design.pins[a], design.pins[z]
        _require(dst not in parent and src != dst and loads[dst] >= 2,
                 f"Invalid output net for buffer {inst}")
        parent[dst] = src
        sources[dst] = z
        inputs.add(src)
    if drivers is not None:
        seen = set()
        for key in drivers:
            _require(key in design.pins, f"Missing buffer driver {key}")
            net = design.pins[key]
            _require(net in inputs and net not in seen, f"Duplicate or unrelated driver on {net}")
            if net in sources or key[0] in buffers:
                _require(sources.get(net) == key, f"Invalid upstream driver {key} on {net}")
            seen.add(net)
        _require(seen == inputs, "Missing driver evidence on buffered net")

    roots = {}
    for net in loads:
        trail = set()
        here = net
        while here in parent and here not in roots:
            _require(here not in trail, f"Buffer cycle on {net}")
            trail.add(here)
            here = parent[here]
        root = roots.get(here, here)
        roots[net] = root
        for part in trail:
            roots[part] = root
    return roots


def _sources(design, cells, buffers, roots):
    """Name each contracted signal by its surviving driver, independent of net names."""
    sources, opaque = {}, defaultdict(set)
    for key, net in design.pins.items():
        inst, pin = key
        if inst in buffers:
            continue
        root = roots[net]
        if inst == "PIN":
            output = design.ports[pin] == "INPUT"
        else:
            cell = cells.get(design.masters[inst])
            if not cell:
                opaque[root].add(key)
                continue
            _require(pin in cell[0], f"Unknown Liberty pin {inst}/{pin}")
            output = cell[0][pin][0] == "output"
        if output:
            _require(net == root and root not in sources, f"Merged original drivers on {net}")
            sources[root] = key
    # Black-box outputs may not have a scalar Liberty model. Preserve their
    # complete opaque terminal sets and require the independent OpenDB check.
    for root in set(roots.values()) - sources.keys():
        _require(opaque[root], f"Split original net or missing driver on {root}")
        sources[root] = (None, frozenset(opaque[root]))
    return sources


def _inputs(inst, pins, signals):
    inputs = {}
    for p, (role, _) in pins.items():
        if role == "input":
            _require((inst, p) in signals, f"Missing input at {inst}/{p}")
            inputs[p] = signals[inst, p]
    return inputs


def _clone_sources(before, after, cells, clones, old, new):
    """Match by function and input drivers, even after a resize or a pin swap."""
    if not clones:
        return {}
    index = defaultdict(list)

    def lookup_key(master, pins, inputs):
        return _upper(master), tuple(sorted(pins.items())), frozenset(inputs.values())

    for inst, master in before.masters.items():
        cell = cells.get(master)
        if not cell or cell[1]:
            continue
        pins = cell[0]
        outputs = [pin for pin, (role, _) in pins.items() if role == "output"]
        if len(outputs) != 1 or (inst, outputs[0]) not in old:
            continue
        inputs = _inputs(inst, pins, old)
        index[lookup_key(master, pins, inputs)].append(((inst, outputs[0]), inputs))
    alias = {}
    pending = set(clones)
    loads = Counter(new.values())
    prior_drivers = defaultdict(set)
    for key, src in new.items():
        if src[0] in clones and key in old:
            prior_drivers[src].add(old[key])
    while pending:
        ready = set()
        for inst in pending:
            master = after.masters[inst]
            pins, state = cells[master]
            outputs = [p for p, (role, _) in pins.items() if role == "output"]
            _require(not state and len(outputs) == 1 and len(pins) > 1, f"Invalid gate clone {inst}")
            output = (inst, outputs[0])
            _require(loads[output] > 1, f"Dangling clone {inst}")
            inputs = _inputs(inst, pins, new)
            if any(src[0] in pending for src in inputs.values()):
                continue
            inputs = {p: alias.get(src, src) for p, src in inputs.items()}
            candidates = [src for src, values in index[lookup_key(master, pins, inputs)]
                          if equivalent_inputs(pins, values, inputs)]
            # Repeated equivalent gates may share their inputs. Disambiguate
            # using the original drivers of the clone's surviving loads.
            if len(candidates) > 1:
                candidates = [src for src in candidates if src in prior_drivers[output]]
            _require(len(candidates) == 1, f"No unique equivalent source gate for clone {inst}")
            alias[output] = candidates[0]
            ready.add(inst)
        _require(ready, "Cycle among cloned gates")
        pending -= ready
    return alias


def _connectivity(before, after, cells, edits, drivers):
    buffers, removed, clones = edits["buffer"], edits["remove"], edits["clone"]
    old_roots = _roots(before, removed)
    new_roots = _roots(after, buffers, drivers)
    old_src = _sources(before, cells, removed, old_roots)
    new_src = _sources(after, cells, buffers, new_roots)
    for key in drivers:
        if key[0] not in buffers:
            src = new_src[new_roots[after.pins[key]]]
            _require(src == key or (src[0] is None and key in src[1]), f"Invalid upstream driver {key}")
    old = {k: old_src[old_roots[v]] for k, v in before.pins.items() if k[0] not in removed}
    new = {k: new_src[new_roots[v]] for k, v in after.pins.items() if k[0] not in buffers}
    _require(old.keys() == {k for k in new if k[0] not in clones}, "Original terminals changed")
    aliases = _clone_sources(before, after, cells, clones, old, new)
    # A newly inserted non-inverting buffer can also be a parallel copy
    # of a retained buffer. Verify both its input and its physical tier.
    added = {after.pins[i, z]: master for i, (master, _, z) in buffers.items()}

    def parallel_copy(key, src, target):
        master = added.get(after.pins[key])
        original, out = src
        old_master = before.masters.get(original)
        if not master or not old_master or _upper(master) != _upper(old_master):
            return False
        if cells[master] != cells.get(old_master):
            return False
        return old[original, cells[master][0][out][1]] == target

    swapped = set()
    for key, src in old.items():
        target = aliases.get(new[key], new[key])
        if src == target or parallel_copy(key, src, target):
            continue
        inst, pin = key
        cell = cells.get(before.masters.get(inst))
        _require(cell and not cell[1] and cell[0][pin][0] == "input",
                 f"Split original or merged original net at {key}")
        if inst in swapped:
            continue
        expected = _inputs(inst, cell[0], old)
        actual = {p: aliases.get(s, s) for p, s in _inputs(inst, cell[0], new).items()}
        # A load may see a pin permutation and a parallel copy in one ECO.
        missing = Counter(expected.values()) - Counter(actual.values())
        for p, driver in actual.items():
            candidates = [d for d, n in missing.items() if n and parallel_copy((inst, p), d, driver)]
            if len(candidates) == 1:
                actual[p] = candidates[0]
                missing[actual[p]] -= 1
        _require(equivalent_inputs(cell[0], expected, actual),
                 f"Split original net or inequivalent pin swap at {inst}")
        swapped.add(inst)
    # Intermediate pins may change, but a wholly local net cannot acquire a
    # cell on the other tier just to bridge two local endpoints.
    tiers = {old_src[r]: mask for r, mask in _tiers(before, old_roots).items()}
    for inst, (master, pin, _) in buffers.items():
        src = new_src[new_roots[after.pins[inst, pin]]]
        _require(_upper(master) in tiers[aliases.get(src, src)], f"Cross-die detour at {inst}")
    return len(swapped)


def validate_repair(original_dir, repaired_dir, lib_files=None):
    """Validate two 4_cts triples and the Tcl repair manifest. Return JSON-ready counts."""
    original_dir, repaired_dir = Path(original_dir), Path(repaired_dir)
    before, after = (_read(directory, "4_cts") for directory in (original_dir, repaired_dir))
    _require((original_dir / "4_cts.sdc").read_bytes() == (repaired_dir / "4_cts.sdc").read_bytes(),
             "SDC changed during repair")
    _require((before.top, before.units, before.die, before.ports, before.io_locations, before.fixed)
             == (after.top, after.units, after.die, after.ports, after.io_locations, after.fixed)
             and not after.unplaced, "Design, port, fixed instance or placement contract changed")
    edits, pg, drivers = _manifest(repaired_dir / "repair_cells.tsv")
    buffers, removed, clones, resized = (edits[k] for k in ("buffer", "remove", "clone", "resize"))
    _require(after.masters.keys() - before.masters.keys() == buffers.keys() | clones.keys()
             and before.masters.keys() - after.masters.keys() == removed.keys(),
             "Missing or unverified repair instance")
    expected = {i: (master, after.masters[i]) for i, master in before.masters.items()
                if i not in removed and master != after.masters[i]}
    _require(resized == expected, "Unverified master changes")
    required = {name for pair in resized.values() for name in pair}
    required.update(row[0] for group in (buffers, removed, clones) for row in group.values())
    cells = _signatures(set(before.masters.values()) | set(after.masters.values()), required, lib_files)
    for inst, (old, new) in resized.items():
        _require(_upper(old) == _upper(new) and cells[old] == cells[new],
                 f"Changed die or logical function at {inst}")
    for design, group in ((before, removed), (after, buffers), (after, clones)):
        pins = defaultdict(set)
        for inst, pin in design.pins:
            if inst in group:
                pins[inst].add(pin)
        for inst, (master, *io) in group.items():
            _require(design.masters[inst] == master and pins[inst] == cells[master][0].keys(),
                     f"Unexpected master or terminals at {inst}")
            if group is not clones:
                pin_in, pin_out = io
                _require(cells[master] == ({pin_in: ("input", ""), pin_out: ("output", pin_in)}, ()),
                         f"Unverified non-inverting buffer {inst}")
    _require(before.supplies == after.supplies and before.grids == after.grids,
             "Supply nets or routed power grid changed")
    old_pg, new_pg = _power(original_dir, before), _power(repaired_dir, after)
    _require(all(new_pg.get(k) == net for k, net in old_pg.items() if k[0] not in removed),
             "Original PG connection dropped or changed")
    changed = buffers.keys() | resized.keys() | clones.keys()
    _require(pg == {key: net for key, net in new_pg.items() if key[0] in changed},
             "Manifest PG terminals differ from DEF")
    rails = defaultdict(set)
    for (inst, _), net in pg.items():
        rails[inst].add(net)
    for inst in changed:
        prefix = "TOP" if _upper(after.masters[inst]) else "BOT"
        _require(rails[inst] == {prefix + "_VDD", prefix + "_VSS"}, f"Missing PG for {inst}")
    swapped = _connectivity(before, after, cells, edits, drivers)
    return {"status": "passed", "method": "liberty_driver_and_function_check",
            "buffers": len(buffers), "resized": len(resized), "removed_buffers": len(removed),
            "clones": len(clones), "swapped_instances": swapped,
            "original_nets": len(set(before.pins.values())), "original_terminals": len(before.pins),
            "mixed_nets": sum(len(mask) == 2 for mask in _tiers(before, None).values()),
            "mixed_nets_after": sum(len(mask) == 2 for mask in _tiers(after, None).values()),
            "pg_terminals": len(new_pg), "sdc_unchanged": True, "formal_equivalence": "not_run"}
