"""Validate MAGE's documented placement format before OpenROAD imports it."""
import argparse
import csv
import json
import math
import re
from pathlib import Path

NUMBER = r"[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?"
LINE = re.compile(r'^place_macro\s+("(?:[^"\\]|\\.)*"|\{[^{}]*\}|[^\s;]+)\s+(' + NUMBER + r')\s+(' + NUMBER + r')\s+("(?:R0|MX|MY|R180)"|\{(?:R0|MX|MY|R180)\}|(?:R0|MX|MY|R180))\s*$')


def name_token(token, expected_names=None):
    if token.startswith('{'):
        return token[1:-1]
    if token.startswith('"'):
        token = token[1:-1]
    # Decode Tcl quoting, without evaluating variable or command substitutions.
    decoded = re.sub(r'\\([\\"\[\]$;{} ])', r'\1', token)
    if expected_names is not None:
        # OpenDB DEF identifiers can themselves contain literal backslashes.
        # Match the declared inventory rather than guessing how the model quoted
        # them. Reject a token if both interpretations name different macros.
        matches = {name for name in (token, decoded) if name in expected_names}
        if len(matches) > 1:
            raise ValueError('Ambiguous macro name quoting: '+token)
        if matches:
            return matches.pop()
    return decoded


def read_placement(path, expected_names=None):
    result = {}
    for line_no, line in enumerate(Path(path).read_text().splitlines(), 1):
        line = line.strip()
        if not line or line.startswith('#'):
            continue
        match = LINE.fullmatch(line)
        if not match:
            raise ValueError('Unsupported placement statement at line %d' % line_no)
        name = name_token(match.group(1), expected_names)
        if name in result:
            raise ValueError('Duplicate macro: ' + name)
        if any(c in name for c in '\t\r\n'):
            raise ValueError('Invalid macro name')
        result[name] = [float(match.group(2)), float(match.group(3)), match.group(4).strip('"{}')]
    return result


def tcl_round(value):
    return math.floor(value + .5) if value >= 0 else math.ceil(value - .5)


def validate(data_dir, design, placement, snap=False):
    data_dir = Path(data_dir)
    meta = json.loads((data_dir / 'openroad_metadata.json').read_text())
    with (data_dir / (design + '_macro.csv')).open() as f:
        macros = {r['Name']: r for r in csv.DictReader(f)}
    if set(macros) != set(placement):
        raise ValueError('Macro coverage mismatch: missing=%s unexpected=%s' %
                         (sorted(set(macros) - set(placement)), sorted(set(placement) - set(macros))))
    core = meta['core_um']
    grid = meta['site_um']
    boxes = []
    normalized = {}
    for name, (x, y, orient) in placement.items():
        if not (math.isfinite(x) and math.isfinite(y)):
            raise ValueError('Non-finite macro location: ' + name)
        macro = macros[name]
        allowed = meta['allowed_orientations'].get(macro['Master'], ['R0'])
        if orient not in allowed:
            raise ValueError('Orientation %s not allowed for %s' % (orient, name))
        if snap:
            x = core[0] + tcl_round((x - core[0]) / grid[0]) * grid[0]
            y = core[1] + tcl_round((y - core[1]) / grid[1]) * grid[1]
        # Match the exact OpenDB importer's unavoidable integer DBU rounding.
        # Standard-cell site/row snapping is optional for macros and would alter
        # the independently audited layout, including abutted stacks.
        dbu = meta['dbu_per_micron']
        x, y = tcl_round(x*dbu)/dbu, tcl_round(y*dbu)/dbu
        w, h = float(macro['Width']), float(macro['Height'])
        tolerance = 0.5 / meta['dbu_per_micron']
        if x < core[0] - tolerance or y < core[1] - tolerance or x+w > core[2] + tolerance or y+h > core[3] + tolerance:
            raise ValueError('Macro outside core after grid snap: ' + name)
        for other, ox, oy, ow, oh in boxes:
            if min(x+w, ox+ow) - max(x, ox) > tolerance and min(y+h, oy+oh) - max(y, oy) > tolerance:
                raise ValueError('Macro overlap after grid snap: %s / %s' % (name, other))
        boxes.append((name, x, y, w, h))
        normalized[name] = (x, y, orient)
    return normalized, meta


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--data-dir', required=True)
    parser.add_argument('--design', required=True)
    parser.add_argument('--placement', required=True)
    parser.add_argument('--output', required=True)
    parser.add_argument('--snap-to-site-grid', action='store_true')
    args = parser.parse_args()
    with (Path(args.data_dir)/(args.design+'_macro.csv')).open() as f:
        expected_names = {r['Name'] for r in csv.DictReader(f)}
    placements, meta = validate(args.data_dir, args.design,
                                read_placement(args.placement, expected_names),
                                snap=args.snap_to_site_grid)
    with open(args.output, 'w') as f:
        writer = csv.writer(f, delimiter='\t', lineterminator='\n')
        writer.writerow(['Name', 'X', 'Y', 'Orient'])
        for name in sorted(placements):
            writer.writerow([name, *placements[name]])
    print(json.dumps({'status': 'valid', 'tier': meta['tier'], 'macros': len(placements),
                      'units': 'microns', 'grid_policy': 'site' if args.snap_to_site_grid else 'exact_dbu'}))


if __name__ == '__main__':
    main()
