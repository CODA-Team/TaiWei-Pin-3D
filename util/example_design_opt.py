#!/usr/bin/env python3
"""No-op DesignOpt adapter for testing a new external tool installation."""

import argparse
import os
from pathlib import Path
import shutil


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, default=os.getenv("TAIWEI_INPUT_DIR"))
    parser.add_argument("--output", type=Path, default=os.getenv("TAIWEI_OUTPUT_DIR"))
    args = parser.parse_args()
    if not args.input or not args.output:
        parser.error("Run make external-design-opt or supply --input and --output")

    # An optimizer writes its placed DEF and matching netlist here.
    # TaiWei carries the source SDC into the published checkpoint.
    for ext in ("def", "v"):
        with (args.input / f"3_legalize.{ext}").open("rb") as src:
            with (args.output / f"3_place.{ext}").open("xb") as dst:
                shutil.copyfileobj(src, dst)


if __name__ == "__main__":
    main()
