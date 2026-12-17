"""SweRV uses clock gating as a functional register enable."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
YOSYS = shutil.which(os.environ.get("YOSYS_EXE") or "yosys")
STA = shutil.which(os.environ.get("STA_EXE") or "sta")
TECHS = ("nangate45_3D", "asap7_3D", "asap7_nangate45_3D")


class SweRVTests(unittest.TestCase):
    @unittest.skipUnless(YOSYS, "requires Yosys")
    def test_write_hold_and_scan(self):
        for tech in TECHS:
            with self.subTest(tech=tech):
                script = (
                    "read_verilog -sv -defer designs/src/swerv/swerv_wrapper.sv2v.v "
                    f"designs/{tech}/swerv_wrapper/macros.v; "
                    "read_verilog -formal -sv tests/unit/fixtures/swerv_hold.sv; "
                    "hierarchy -check -top swerv_hold; proc; flatten; opt; chformal -lower; check -assert; "
                    "sim -assert -clock clk -resetn rst_l -rstlen 2 -n 9 -zinit"
                )
                result = subprocess.run([str(Path(YOSYS).resolve()), "-q", "-p", script], cwd=ROOT,
                                        text=True, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    @unittest.skipUnless(STA, "requires OpenSTA")
    def test_debug_port_budgets(self):
        # Only the interface is needed to verify object selection and delays.
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            (work / "ports.v").write_text(
                "module swerv_wrapper(clk, rst_l, trace, jtag_tck, jtag_tms, jtag_tdi, "
                "jtag_trst_n, jtag_id, jtag_tdo);\n"
                "input clk, rst_l, jtag_tck, jtag_tms, jtag_tdi, jtag_trst_n;\n"
                "input [31:1] jtag_id; output trace, jtag_tdo; endmodule\n"
            )
            for tech in TECHS:
                with self.subTest(tech=tech):
                    sdc = ROOT / "designs" / tech / "swerv_wrapper/constraint.sdc"
                    if tech == "asap7_3D":
                        lib = ROOT / "platforms/asap7/lib/NLDM/asap7sc7p5t_AO_RVT_FF_nldm_211120.lib"
                    else:
                        lib = ROOT / "platforms/nangate45/lib/NangateOpenCellLibrary_typical.lib"
                    (work / "check.tcl").write_text(
                        f"read_liberty {{{lib}}}\nread_verilog ports.v\n"
                        f"link_design swerv_wrapper\nread_sdc {{{sdc}}}\n"
                        "if {![check_setup -no_input_delay -no_output_delay]} { exit 1 }\n"
                        f"write_sdc {tech}.sdc\n"
                    )
                    result = subprocess.run([str(Path(STA).resolve()), "-no_init", "-exit", "check.tcl"], cwd=work,
                                            text=True, capture_output=True)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    saved = (work / f"{tech}.sdc").read_text()
                    clocks = dict(re.findall(r"create_clock -name (\w+) -period ([\d.]+)", saved))
                    self.assertEqual(float(clocks["jtag_clock"]), 2 * float(clocks["core_clock"]))
                    self.assertIn("-asynchronous", saved)
                    delays = [line for line in saved.splitlines() if "_delay " in line]
                    self.assertEqual(len(delays), 2 + 35 * 2)
                    for line in delays:
                        self.assertEqual("jtag_clock" in line, "jtag_" in line.split("get_ports")[-1])
                        self.assertNotIn("{jtag_tck}", line)
                        self.assertEqual("-clock_fall" in line,
                                         "jtag_clock" in line and "set_input_delay" in line)

    def test_mixed_gate_pin_mapping(self):
        path = ROOT / "platforms/asap7_nangate45_3D/map.json"
        gate = json.loads(path.read_text())["cells"]["CLKGATETST_X1"]
        for tier in ("bottom", "upper"):
            with self.subTest(tier=tier):
                mapping = gate[tier]["pin_map"]
                self.assertEqual(mapping["SE"], "SE")
                self.assertCountEqual(mapping, gate["base"]["pins"])
                self.assertCountEqual(mapping.values(), gate[tier]["pins"])

    @unittest.skipUnless(STA, "requires OpenSTA")
    def test_mixed_ram_endpoints(self):
        # Both views use whole-word writes. The internal mask has no pin,
        # while the real write-data bus must retain its setup/hold checks.
        for platform, folder, suffix in (("asap7_nangate45", "lib", ""),
                                         ("asap7_nangate45_3D", "lib_bottom", "_bottom")):
            libs = sorted((ROOT / "platforms" / platform / folder / "fakeram").glob("fakeram45_*.lib"))
            self.assertTrue(libs)
            for lib in libs:
                with self.subTest(lib=lib.name), tempfile.TemporaryDirectory() as tmp:
                    work = Path(tmp)
                    name = lib.name.split(".")[0]
                    depth, width = map(int, name.split("_")[1].split("x"))
                    (work / "ram.v").write_text(
                        "module ram(clk, we, ce, address, data, q);\n"
                        f"input clk, we, ce; input [{(depth - 1).bit_length() - 1}:0] address;\n"
                        f"input [{width-1}:0] data; output [{width-1}:0] q;\n"
                        f"{name}{suffix} mem(.clk(clk), .we_in(we), .ce_in(ce), "
                        ".addr_in(address), .wd_in(data), .rd_out(q));\nendmodule\n"
                    )
                    (work / "check.tcl").write_text(
                        f"read_liberty {{{lib}}}\nread_verilog ram.v\nlink_design ram\n"
                        "create_clock -period 10 [get_ports clk]\n"
                        "set_input_delay 1 -clock clk [all_inputs -no_clocks]\n"
                        "set_output_delay 1 -clock clk [all_outputs]\n"
                        "if {![check_setup -verbose -unconstrained_endpoints]} { exit 1 }\n"
                        "foreach mode {min max} {\n"
                        "  set pin [get_pins {mem/wd_in[0]}]\n"
                        "  if {![llength [find_timing_paths -to $pin -path_delay $mode]]} { exit 1 }\n"
                        "}\n"
                    )
                    result = subprocess.run([str(Path(STA).resolve()), "-no_init", "-exit", "check.tcl"], cwd=work,
                                            text=True, capture_output=True)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
