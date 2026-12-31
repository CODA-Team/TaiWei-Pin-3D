#!/usr/bin/env python3
"""Exercise the Nangate45_3D stack barrier on deliberately illegal and legal nets.

Run with --openroad /path/to/stack_openroad --work /path/to/new/directory.
An optional --reference runs the same inputs on stock OpenROAD too. Every
probe invokes detailed_route once. No HBT via exists in any input DEF.
"""

import argparse
import json
import os
from pathlib import Path
import re
import resource
import subprocess


PLATFORM = Path(__file__).resolve().parents[3] / "platforms/nangate45_3D"
BARRIER = "M10,M9_m"
BAD_ENV = {
    "bad_format": ("M10,M9_m,M8", "DRT-0983"),
    "bad_order": ("M9_m,M10", "DRT-0984"),
    "same_layer": ("M9,M9", "DRT-0984"),
    "cut": ("via9,M9_m", "DRT-0984"),
    "missing": ("M10,NO_SUCH", "DRT-0984"),
    "same_die": ("M8,M9", "DRT-0984"),
    "empty": ("", "DRT-0983"),
}
TCL = """\
set platform $::env(SMOKE_PLATFORM)
read_lef $platform/lef/nangate45_3D.lef
read_def input.def
source $platform/make_tracks.tcl
set_routing_layers -signal M2-M1_m
pin_access
read_guides route.guide
detailed_route -no_pin_access -droute_end_iter 1 -output_drc drc.rpt -verbose 1
puts "ROUTED [design_is_routed] DRC [detailed_route_num_drvs]"
write_def result.def
"""

# Each entry gives two fixed pins, then the two routing guides in DEF units.
# The legal fixture uses separate subnets with aligned HBT_B and HBT_T pins.
# The ordinary vias on both sides must remain usable with the barrier enabled.
FIXTURES = {
    "cross": {
        "victim": (("A", "M10", 16190, 16140), ("B", "M9_m", 41790, 41740),
                   "11400 11400 17100 45600", "11400 39900 45600 45600"),
    },
    "coincident": {
        "victim": (("A", "M10", 16190, 16140), ("B", "M9_m", 16190, 16140),
                   "11400 11400 17100 17100", "11400 11400 17100 17100"),
    },
    "bottom_detour": {
        "victim": (("A", "M10", 16190, 16140), ("B", "M10", 41790, 16140),
                   "11400 11400 45600 17100", None),
    },
    "top_detour": {
        "victim": (("A", "M9_m", 16190, 16140), ("B", "M9_m", 16190, 41740),
                   "11400 11400 17100 45600", None),
    },
    "fixed": {
        "bottom": (("A", "M9", 41790, 16140), ("HBT_B", "M10", 16190, 41740),
                   "11400 11400 45600 17100", "11400 11400 17100 45600"),
        "top": (("HBT_T", "M9_m", 16190, 41740), ("B", "M8_m", 41790, 16140),
                "11400 39900 45600 45600", "39900 11400 45600 45600"),
    },
}

# Both pins and the *only* guide are local to the same die. Force an obstacle
# detour to test actual maze search independently of the cross-guide guard.
WALLS = {
    "bottom_detour": (("M10", "M9"), "( 25790 0 ) ( 32190 114000 )"),
    "top_detour": (("M9_m", "M8_m"), "( 0 25740 ) ( 114000 32140 )"),
}


def write_fixture(root, case):
    nets = FIXTURES[case]
    pins, connections, guides = [], [], []
    for net, (a, b, box_a, box_b) in nets.items():
        for direction, (name, layer, x, y) in zip(("INPUT", "OUTPUT"), (a, b)):
            pins.append(f"- {name} + NET {net} + DIRECTION {direction} + USE SIGNAL + PORT\n"
                        f"    + LAYER {layer} ( -800 -800 ) ( 800 800 ) + FIXED ( {x} {y} ) N ;")
        connections.append(f"- {net} ( PIN {a[0]} ) ( PIN {b[0]} ) + USE SIGNAL ;")
        guides.extend([net, "(", f"{box_a} {a[1]}"])
        if box_b:
            guides.append(f"{box_b} {b[1]}")
        guides.append(")")
    blocks = []
    if case in WALLS:
        layers, box = WALLS[case]
        blocks = ["BLOCKAGES 2 ;", *(f"- LAYER {name} RECT {box} ;" for name in layers),
                  "END BLOCKAGES"]
    lines = ['VERSION 5.8 ;', 'DIVIDERCHAR "/" ;', 'BUSBITCHARS "[]" ;',
             "DESIGN stack_barrier ;", "UNITS DISTANCE MICRONS 2000 ;",
             "DIEAREA ( 0 0 ) ( 114000 114000 ) ;",
             "GCELLGRID X 0 DO 21 STEP 5700 ;", "GCELLGRID Y 0 DO 21 STEP 5700 ;",
             "COMPONENTS 0 ;", "END COMPONENTS", f"PINS {len(pins)} ;", *pins,
             "END PINS", *blocks, f"NETS {len(nets)} ;", *connections, "END NETS", "END DESIGN"]
    (root / "input.def").write_text("\n".join(lines) + "\n")
    (root / "route.guide").write_text("\n".join(guides) + "\n")
    (root / "probe.tcl").write_text(TCL)


def probe(args, case, mode):
    root = args.work / f"{case}_{mode}"
    root.mkdir()
    write_fixture(root, case)
    binary = args.reference if mode == "stock" else args.openroad
    env = dict(os.environ, SMOKE_PLATFORM=str(args.platform))
    env.pop("PIN3D_DRT_BARRIER", None)
    if mode == "on":
        env["PIN3D_DRT_BARRIER"] = BARRIER
    elif mode in BAD_ENV:
        env["PIN3D_DRT_BARRIER"] = BAD_ENV[mode][0]
    with (root / "probe.log").open("w") as log:
        run = subprocess.run([binary, "-no_init", "-threads", "1", "-exit", "probe.tcl"],
                             cwd=root, env=env, timeout=30, stdout=log, stderr=subprocess.STDOUT)
    log = (root / "probe.log").read_text()
    result = root / "result.def"
    routes = result.read_text().split("END PINS")[-1] if result.exists() else ""
    vias = re.findall(r"\b(?:hb_layer|via\d+(?:_m)?)_\d+\b", routes)
    active = "PIN3D_DRT_BARRIER_ACTIVE" in log
    if active != (mode == "on") or (active and f"PIN3D_DRT_BARRIER_ACTIVE {BARRIER}" not in log):
        raise ValueError(f"Unexpected barrier activation in {root}")
    errors = re.findall(r"\[ERROR (DRT-\d+)\]", log)
    if mode in BAD_ENV:
        if run.returncode != 1 or errors != [BAD_ENV[mode][1]] or result.exists():
            raise ValueError(f"Expected an invalid configuration rejection in {root}")
        outcome = "invalid"
    elif case in ("cross", "coincident") and active:
        # A timeout, crash or unrelated input error must never count as a pass.
        if (run.returncode != 1 or errors != ["DRT-0987"] or result.exists()
                or "forbids cross-die guides for net victim" not in log):
            raise ValueError(f"Expected a clean guide rejection in {root}")
        outcome = "blocked"
    else:
        if run.returncode or errors or "ROUTED 1 DRC 0" not in log:
            raise ValueError(f"Expected a clean route in {root}")
        if case == "fixed":
            for net, (a, b, _, _) in FIXTURES[case].items():
                body = routes.split(f"- {net} ", 1)[1].split(";", 1)[0]
                layers = set(re.findall(r"(?:ROUTED|NEW) (\w+)", body))
                if layers != {a[1], b[1]}:
                    raise ValueError(f"{net} used unexpected layers {layers} in {root}")
            if sorted(re.sub(r"_\d+$", "", v) for v in vias) != ["via8_m", "via9"]:
                raise ValueError(f"Expected exactly the two local vias in {root}")
        elif case in WALLS and active:
            layers = re.findall(r"(?:ROUTED|NEW) (\w+)", routes)
            top = case == "top_detour"
            if (not layers or any(layer.endswith("_m") != top for layer in layers)
                    or any(v.startswith("hb_layer_") for v in vias)):
                raise ValueError(f"Nonlocal detour despite the barrier in {root}")
        elif sum(v.startswith("hb_layer_") for v in vias) != (2 if case in WALLS else 1):
            raise ValueError(f"Unexpected cross-die via count in the control {root}")
        outcome = "routed"
    return {"case": case, "mode": mode, "active": active, "exit": run.returncode,
            "setting": env.get("PIN3D_DRT_BARRIER"), "errors": errors,
            "outcome": outcome, "vias": vias, "version": log.splitlines()[0].strip()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--openroad", required=True, type=Path)
    parser.add_argument("--reference", type=Path)
    parser.add_argument("--bad-env", action="store_true", help="also check invalid barriers")
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--platform", type=Path, default=PLATFORM)
    args = parser.parse_args()
    for name in ("openroad", "reference", "platform"):
        if getattr(args, name):
            setattr(args, name, getattr(args, name).resolve(strict=True))
    args.work.mkdir(parents=True)
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    modes = ["stock", "off", "on"] if args.reference else ["off", "on"]
    results = [probe(args, case, mode) for case in FIXTURES for mode in modes]
    if args.bad_env:
        results.extend(probe(args, "fixed", mode) for mode in BAD_ENV)
    (args.work / "results.json").write_text(json.dumps(results, indent=2) + "\n")
    for row in results:
        print("PASS", row["case"], row["mode"], row["outcome"], *row["vias"])


if __name__ == "__main__":
    main()
