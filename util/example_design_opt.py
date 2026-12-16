#!/usr/bin/env python3
"""Exercise the DesignOpt interface without optimizing the design."""

from os import environ
from shutil import copyfile


if __name__ == "__main__":
    if not all(environ.get(name) for name in ("DEF_IN", "DEF_OUT", "V_IN", "V_OUT")):
        raise SystemExit("Run this example with make external-design-opt. See DOC/stage_exchange.md.")

    # Replace these two copies with your optimizer. TaiWei keeps the input SDC.
    copyfile(environ["DEF_IN"], environ["DEF_OUT"])
    copyfile(environ["V_IN"], environ["V_OUT"])
