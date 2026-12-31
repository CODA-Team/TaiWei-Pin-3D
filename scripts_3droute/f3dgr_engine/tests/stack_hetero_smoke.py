#!/usr/bin/env python3
"""Check that M8,M6_m blocks access to the intervening M9 and M10.

Both pins and the only guide are on M8. A wall on M7/M8 makes the normal
router prefer borrowing M9. With the barrier, it has to detour via M6 or below.
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess

from stack_barrier_smoke import TCL


PLATFORM = Path(__file__).resolve().parents[3] / "platforms/asap7_nangate45_3D"
DEF = """VERSION 5.8 ;
DIVIDERCHAR "/" ;
BUSBITCHARS "[]" ;
DESIGN stack_hetero ;
UNITS DISTANCE MICRONS 1000 ;
DIEAREA ( 0 0 ) ( 57000 57000 ) ;
GCELLGRID X 0 DO 21 STEP 2850 ;
GCELLGRID Y 0 DO 21 STEP 2850 ;
COMPONENTS 0 ;
END COMPONENTS
PINS 2 ;
- A + NET victim + DIRECTION INPUT + USE SIGNAL + PORT
    + LAYER M8 ( -400 -400 ) ( 400 400 ) + FIXED ( 8095 8070 ) N ;
- B + NET victim + DIRECTION OUTPUT + USE SIGNAL + PORT
    + LAYER M8 ( -400 -400 ) ( 400 400 ) + FIXED ( 20895 8070 ) N ;
END PINS
BLOCKAGES 2 ;
- LAYER M8 RECT ( 12895 0 ) ( 16095 57000 ) ;
- LAYER M7 RECT ( 12895 0 ) ( 16095 57000 ) ;
END BLOCKAGES
NETS 1 ;
- victim ( PIN A ) ( PIN B ) + USE SIGNAL ;
END NETS
END DESIGN
"""


def probe(args, active):
    work = args.work / ("on" if active else "off")
    work.mkdir()
    (work / "input.def").write_text(DEF)
    (work / "route.guide").write_text("victim\n(\n5700 5700 22800 8550 M8\n)\n")
    (work / "probe.tcl").write_text(TCL.replace("nangate45_3D.lef", "asap7_nangate45_3D.lef"))
    env = dict(os.environ, SMOKE_PLATFORM=str(args.platform.resolve(strict=True)))
    env.pop("PIN3D_DRT_BARRIER", None)
    if active:
        env["PIN3D_DRT_BARRIER"] = "M8,M6_m"
    with (work / "probe.log").open("w") as log:
        subprocess.run([args.openroad.resolve(strict=True), "-no_init", "-threads", "1",
                        "-exit", "probe.tcl"], cwd=work, env=env, timeout=30, check=True,
                       stdout=log, stderr=subprocess.STDOUT)
    log = (work / "probe.log").read_text()
    markers = re.findall(r"PIN3D_DRT_BARRIER_ACTIVE (\S+)", log)
    if "ROUTED 1 DRC 0" not in log or markers != (["M8,M6_m"] if active else []):
        raise RuntimeError(f"unexpected routing status or barrier marker in {work}")
    route = (work / "result.def").read_text().split("NETS 1 ;", 1)[1]
    layers = set(re.findall(r"(?:ROUTED|NEW) (\w+)", route))
    vias = re.findall(r"\b(?:hb_layer|via\d+|V\d+)(?:_m)?_\d+\b", route)
    if active:
        if (not {"M8", "M7", "M6"} <= layers <= {f"M{n}" for n in range(1, 9)}
                or not vias or any(not re.fullmatch(r"via[1-7]_\d+", v) for v in vias)):
            raise RuntimeError(f"expected only local detour layers in {work}")
    elif "M9" not in layers or sum(v.startswith("via8_") for v in vias) != 2:
        raise RuntimeError(f"control did not borrow M9 in {work}")
    return dict(active=active, layers=sorted(layers), vias=vias)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--openroad", required=True, type=Path)
    parser.add_argument("--work", required=True, type=Path)
    parser.add_argument("--platform", type=Path, default=PLATFORM)
    args = parser.parse_args()
    args.work.mkdir(parents=True)
    results = [probe(args, active) for active in (False, True)]
    (args.work / "results.json").write_text(json.dumps(results, indent=2) + "\n")
    print("PASS", results)


if __name__ == "__main__":
    main()
