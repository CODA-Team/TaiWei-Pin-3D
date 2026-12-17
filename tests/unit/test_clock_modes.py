"""Exercise the benchmark SDCs against the real ANSI port lists, without synthesis."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
STA = shutil.which(os.environ.get("STA_EXE") or "sta")
LIBS = {
    "nangate45": "NangateOpenCellLibrary_typical.lib",
    "asap7": "NLDM/asap7sc7p5t_AO_RVT_FF_nldm_211120.lib",
}
TOPS = {"leon3_vta_bus": "leon3_vta_soc", "rocket_gemmini": "DigitalTop",
        "xiangshan_coupledl2": "CoupledL2"}


class ClockModesTests(unittest.TestCase):
    def test_clock_metadata(self):
        for tech in LIBS:
            for case, top in TOPS.items():
                with self.subTest(tech=tech, case=case):
                    sdc = (ROOT / "designs" / (tech + "_3D") / case / "constraint.sdc").read_text()
                    self.assertIn("current_design " + top, sdc)
                    self.assertIn("-time " + ("ps" if tech == "asap7" else "ns"), sdc)
                    self.assertRegex(sdc, r"(?m)^set clk_period [0-9.]+$")
                    self.assertRegex(sdc, r"(?m)^set clk_port_name \w+$")

    @unittest.skipUnless(STA, "requires OpenSTA")
    def test_io_domains(self):
        for tech, lib in LIBS.items():
            for case, top in TOPS.items():
                for aux in ((0, 1) if top == "CoupledL2" else (0,)):
                    with self.subTest(tech=tech, case=case, aux=aux):
                        saved = self.read_interface(tech, lib, case, top, aux)
                        clocks = re.findall(r"create_clock -name (\w+)", saved)
                        if top == "CoupledL2":
                            self.assertCountEqual(clocks, ["core_clock", "ram_aux_clk"] if aux else ["core_clock"])
                            self.assertIn(f"set_case_analysis {aux} [get_ports {{io_dft_ram_aux_ckbp}}]", saved)
                            continue
                        if top == "leon3_vta_soc":
                            self.assertCountEqual(clocks, ["clk", "clkapb", "erx_clk", "etx_clk"])
                            samples = {"rxd1": "clkapb", "gpioout[0]": "clkapb",
                                       "erx_dv": "erx_clk", "erx_col": "etx_clk", "etx_en": "etx_clk"}
                        else:
                            self.assertCountEqual(clocks, ["core_clock", "debug_clock", "jtag_tck", "serial_tl"])
                            samples = {"resetctrl_hartIsInReset_0": "debug_clock", "debug_dmactive": "jtag_tck",
                                       "debug_systemjtag_jtag_TMS": "jtag_tck", "serial_tl_0_in_valid": "serial_tl",
                                       "serial_tl_0_out_bits_phit[0]": "serial_tl"}
                        for port, clock in samples.items():
                            lines = [line for line in saved.splitlines() if "_delay " in line and
                                     f"[get_ports {{{port}}}]" in line]
                            self.assertEqual(len(lines), 2, port)
                            self.assertEqual(sum("-min" in line for line in lines), 1)
                            self.assertEqual(sum("-max" in line for line in lines), 1)
                            for line in lines:
                                self.assertIn(f"[get_clocks {{{clock}}}]", line)
                                if "-min" in line:
                                    self.assertEqual(float(line.split()[1]), 0)
                                self.assertEqual("-clock_fall" in line, port.endswith("_TMS"))

    def read_interface(self, tech, lib, case, top, aux):
        rtl = (ROOT / "designs/src" / case / tech / "rtl" / (top + ".sv")).read_text()
        header = re.search(rf"(?ms)^module {top}\s*\(.*?^\);", rtl)[0]
        sdc = (ROOT / "designs" / (tech + "_3D") / case / "constraint.sdc").read_text()
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            (work / "ports.v").write_text(header + "\nendmodule\n")
            (work / "modes.sdc").write_text(sdc.replace("set ram_aux_mode 0", f"set ram_aux_mode {aux}"))
            (work / "check.tcl").write_text(
                f"read_liberty {{{ROOT / 'platforms' / tech / 'lib' / lib}}}\n"
                f"read_verilog ports.v\nlink_design {top}\nread_sdc modes.sdc\n"
                "if {![check_setup -no_input_delay -no_output_delay]} { exit 1 }\n"
                "write_sdc roundtrip.sdc\n"
            )
            result = subprocess.run([str(Path(STA).resolve()), "-no_init", "-exit", "check.tcl"],
                                    cwd=work, text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            return (work / "roundtrip.sdc").read_text()
