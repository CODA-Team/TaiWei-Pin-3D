"""Check the actual mixed-library mappings, including output polarity."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
BASE = ROOT / "platforms/asap7_nangate45"
STACK = ROOT / "platforms/asap7_nangate45_3D"
YOSYS = shutil.which(os.environ.get("YOSYS_EXE") or "yosys")
OPENROAD = shutil.which(os.environ.get("OPENROAD_EXE") or "openroad")


class HeterogeneousMappingTest(unittest.TestCase):
    def test_gate_table_matches_both_tiers(self):
        gate = json.loads((STACK / "map.json").read_text())["cells"]["CLKGATETST_X1"]
        row = " ".join(gate[key]["macro"] for key in ("base", "bottom", "upper"))
        rows = [" ".join(line.split()) for line in (BASE / "cells_map.txt").read_text().splitlines()]
        self.assertIn(row, rows)
        self.assertEqual(gate["upper"]["pin_map"]["SE"], "SE")

    @unittest.skipUnless(YOSYS, "requires Yosys")
    def test_enabled_gate_links_to_base_library_with_scan_disabled(self):
        with tempfile.TemporaryDirectory() as temp:
            script = (
                f'read_liberty -lib "{BASE}/lib/NangateOpenCellLibrary_typical.processed.lib"; '
                f'read_verilog -DOPENROAD_CLKGATE "{BASE}/cells_clkgate.v"; '
                'hierarchy -check -top OPENROAD_CLKGATE; write_json gate.json'
            )
            result = subprocess.run([YOSYS, "-q", "-p", script], cwd=temp, text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            top = json.loads((Path(temp) / "gate.json").read_text())["modules"]["OPENROAD_CLKGATE"]
            gate, = top["cells"].values()
            self.assertEqual(gate["type"], "CLKGATETST_X1")
            self.assertEqual(gate["connections"]["SE"], ["0"])

    @unittest.skipUnless(OPENROAD and YOSYS, "requires OpenROAD and Yosys")
    def test_mapped_adders_match_arithmetic(self):
        # Reuse one reserved name, drive top ports directly and leave one
        # output open. Only five upper outputs need polarity correction.
        with tempfile.TemporaryDirectory() as temp:
            work = Path(temp)
            ports = "input a, b, ci, output hs, hc, fs, fc, bs, bc, ts, tc, single"
            (work / "seed.v").write_text(f"""
module mapped({ports});
  HA_X1 hu (.A(a), .B(b), .S(hs), .CO(hc));
  FA_X1 fu (.A(a), .B(b), .CI(ci), .S(fs), .CO(fc));
  HA_X1 hb (.A(a), .B(b), .S(bs), .CO(bc));
  FA_X1 fb (.A(a), .B(b), .CI(ci), .S(ts), .CO(tc));
  HA_X1 PIN3D_inv_1 (.A(a), .B(ci), .S(single));
endmodule
""")
            (work / "gold.v").write_text(f"""
module gold({ports});
  assign {{hc, hs}} = a + b;
  assign {{fc, fs}} = a + b + ci;
  assign {{bc, bs}} = a + b;
  assign {{tc, ts}} = a + b + ci;
  assign single = a ^ ci;
endmodule
""")
            (work / "parts").write_text("hu 0\nfu 0\nhb 1\nfb 1\nPIN3D_inv_1 0\n")
            (work / "map.tcl").write_text(r"""
set root $::env(FIXTURE_ROOT)
foreach script {partition_io json_lite generate_3d_views_utils} {
  source $root/scripts_openroad/$script.tcl
}
proc log_cmd {args} { uplevel 1 $args }
set base $root/platforms/asap7_nangate45
set stack $root/platforms/asap7_nangate45_3D
read_lef $base/lef/NangateOpenCellLibrary.tech.lef
read_lef $base/lef/NangateOpenCellLibrary.macro.mod.processed.lef
read_verilog seed.v
link_design mapped
write_def seed.def
read_lef -tech -tech_name pin3d $stack/lef/asap7_nangate45_3D.lef
foreach tier {upper bottom} {
  read_lef -library -tech_name pin3d [lindex [glob $stack/lef_$tier/*.$tier.processed.lef] 0]
}
set ties {{TIEHIx1_ASAP7_75t_R_upper H} {LOGIC1_X1_bottom Z} {TIELOx1_ASAP7_75t_R_upper L} {LOGIC0_X1_bottom Z}}
set paths {partition_path parts def_out tcl.def v_out tcl.v}
set stats [::pin3d::map_and_write $paths [::pin3d::parse_partition_file parts] \
  [::pin3d::parse_cell_map $stack/map.json] $ties]
if {[dict get $stats output_inverters] != 5} { error "unexpected inserted cells: $stats" }
""")

            def run(*command):
                result = subprocess.run(command, cwd=work, env=dict(os.environ, FIXTURE_ROOT=str(ROOT)),
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, (result.stdout + result.stderr)[-3000:])

            run(OPENROAD, "-no_init", "-threads", "1", "-exit", "map.tcl")
            run(sys.executable, ROOT / "scripts_openroad/generate_3d_views.py", "--cell-map", STACK / "map.json",
                "--partition", "parts", "--def-in", "seed.def", "--v-in", "seed.v",
                "--def-out", "python.def", "--v-out", "python.v")
            libs = [STACK / "lib_bottom/NangateOpenCellLibrary_typical.bottom.processed.lib"]
            for family in ("SIMPLE", "INVBUF"):
                libs.extend((STACK / "lib_upper/NLDM").glob(f"*_{family}_*FF*upper.processed.lib"))
            for impl in ("tcl", "python"):
                with self.subTest(impl=impl):
                    mapped_def = (work / f"{impl}.def").read_text()
                    self.assertIn("COMPONENTS 10 ;", mapped_def)
                    self.assertEqual(mapped_def.count(" INVx1_ASAP7_75t_R_upper "), 5)
                    script = "".join(f'read_liberty -ignore_miss_func -ignore_miss_dir "{lib}"; ' for lib in libs)
                    run(YOSYS, "-q", "-p", script + f"read_verilog gold.v {impl}.v; "
                        "miter -equiv -flatten gold mapped check; hierarchy -check -top check; "
                        "proc; opt; check -assert; sat -verify -prove trigger 0 -show-inputs -show-outputs")
