#!/usr/bin/env python3
"""No-op DesignOpt adapter for testing a new external tool installation."""

import argparse
from pathlib import Path
import shutil


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    # A real optimizer replaces these DEF and Verilog copies with its own
    # connected placement and matching netlist. Preserve all SDC/Tcl bytes.
    for ext in ("def", "v", "sdc"):
        with (args.input / f"3_legalize.{ext}").open("rb") as src:
            with (args.output / f"3_place.{ext}").open("xb") as dst:
                shutil.copyfileobj(src, dst)


if __name__ == "__main__":
    main()
