#!/usr/bin/env python3
"""Prove mapped combinational equivalence at primary and sequential pins.

Hook for stage_exchange.py. The same named sequential instances and masters
must exist on both sides. Retiming and black-box macros need a different LEC.
"""

from __future__ import annotations

import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

if __package__:
    from .flat_netlist import read_verilog
else:
    from flat_netlist import read_verilog

ROOT = Path(__file__).resolve().parents[1]


def libraries():
    explicit = os.environ.get("TAIWEI_LEC_LIBS")
    if explicit:
        return [Path(name).resolve(strict=True) for name in shlex.split(explicit)]
    tech, case = os.getenv("TAIWEI_PLATFORM", ""), os.getenv("TAIWEI_DESIGN", "")
    if not all(re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.+-]*", n) for n in (tech, case)):
        raise ValueError("Use stage_exchange.py or specify TAIWEI_LEC_LIBS")
    output = subprocess.check_output(["make", "-s", "ord-handoff-libs",
                                      f"DESIGN_CONFIG=designs/{tech}/{case}/config.mk"],
                                     text=True, cwd=ROOT)
    return [(ROOT / line.split(" ", 1)[1]).resolve(strict=True)
            for line in output.splitlines() if line.startswith("HANDOFF_LIB ")]


def verify(work, gold, gate):
    yosys = shutil.which(os.getenv("YOSYS_EXE") or "yosys")
    if not yosys:
        raise ValueError("Set YOSYS_EXE or source env.sh")
    reads = []
    for index, lib in enumerate(libraries()):
        name = f"model{index}.lib" + (".gz" if lib.suffix == ".gz" else "")
        (work / name).symlink_to(lib)
        reads.append(f"read_liberty -ignore_miss_func -ignore_miss_dir -ignore_miss_data_latch -ignore_buses {name}")
    if not reads:
        raise ValueError("No Liberty models configured")
    commands, designs = [], {}
    for tag, netlist in (("gold", gold), ("gate", gate)):
        shutil.copyfile(netlist, work / f"{tag}.v")
        top, _, masters, _ = read_verilog((work / f"{tag}.v").read_text())
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", top):
            raise ValueError(f"Unsupported Yosys top identifier {top}")
        designs[tag] = masters
        # Evert sequential cells before flattening. Compare D, CLK, resets,
        # enables and all other inputs, with arbitrary common Q and QN values.
        # A referenced cell omitted by read_liberty must fail hierarchy -check.
        commands.extend(reads + [
            f"read_verilog -noautowire {tag}.v", f"hierarchy -check -top {top}",
            "select -set states t:$*ff* t:$*latch* %u t:$*FF* %u t:$*LATCH* %u %m %C",
            f"select -write {tag}.states @states", "expose -evert @states",
            "flatten", "opt_clean", "check -assert", f"rename {top} {tag}",
            f"design -stash {tag}",
        ])
    commands.extend([
        "design -copy-from gold gold", "design -copy-from gate gate",
        "miter -equiv -flatten gold gate miter", "hierarchy -top miter",
        "opt_clean", "check -assert", "sat -verify -prove trigger 0 miter",
    ])
    (work / "prove.ys").write_text("\n".join(commands) + "\n")
    subprocess.run([str(Path(yosys).resolve()), "-q", "-s", "prove.ys"], cwd=work, check=True)

    def state(tag):
        names = (work / f"{tag}.states").read_text().splitlines()
        return {name: designs[tag][name.split("/", 1)[1]] for name in names}

    sequential = state("gold")
    if sequential != state("gate"):
        raise ValueError("Sequential instance names or Liberty masters changed")
    print(f"Yosys SAT passed at primary ports and {len(sequential)} sequential instances")


if __name__ == "__main__":
    try:
        src, before, dst, after = sys.argv[1:]
        with tempfile.TemporaryDirectory(prefix="taiwei-lec-") as tmp:
            verify(Path(tmp), Path(src) / f"{before}.v", Path(dst) / f"{after}.v")
    except (KeyError, ValueError, OSError, subprocess.CalledProcessError) as exc:
        sys.exit(f"LEC failed: {exc}")
