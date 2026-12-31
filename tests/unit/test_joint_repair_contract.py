"""Adversarial tests of the joint post-GR ECO checkpoint, without EDA tools."""
from pathlib import Path
import tempfile
import unittest

from scripts_3droute.repair_contract import validate_repair


class JointRepairContractTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.old, self.new = root / "cts", root / "eco"
        self.lib = root / "cells.lib"
        self.lib.write_text('library (test) {\n' + ''.join(
            f'cell ({name}) {{ pin (A) {{direction : input;}} '
            f'pin (Z) {{direction : output; function : "{fn}";}} }}\n'
            for name, fn in [("BUF_X1_bottom", "A"), ("BUF_X2_bottom", "A"),
                             ("BUF_X1_upper", "A"), ("INV_X1_bottom", "!A")]) + '}\n')
        self.write(self.old, {"u": ("BUF_X1_bottom", "A", "n"),
                              "v": ("BUF_X1_upper", "n", "Z")})
        self.cells = {"u": ("BUF_X2_bottom", "n2", "n"),
                      "v": ("BUF_X1_upper", "n", "Z"),
                      "a": ("BUF_X1_bottom", "A", "n1"),
                      "b": ("BUF_X1_bottom", "n1", "n2")}
        self.rows = ["resize u BUF_X1_bottom BUF_X2_bottom",
                     "buffer a BUF_X1_bottom A Z", "buffer b BUF_X1_bottom A Z",
                     "driver PIN A", "driver a Z"]

    def write(self, directory, cells):
        directory.mkdir(exist_ok=True)
        comps, gates = [], []
        nets = {"A": ["( PIN A )"], "Z": ["( PIN Z )"]}
        for i, (name, (master, src, dst)) in enumerate(cells.items()):
            comps.append(f"- {name} {master} + PLACED ( {i * 100} 400 ) N ;")
            signals = {"A": src, "Z": dst} if isinstance(src, str) else {**src, "Z": dst}
            terms = ", ".join(f".{pin}({net})" for pin, net in signals.items())
            gates.append(f"{master} {name} ({terms});")
            tier = "TOP" if master.endswith("_upper") else "BOT"
            for pin, net in [*signals.items(), ("VDD", tier + "_VDD"), ("VSS", tier + "_VSS")]:
                nets.setdefault(net, []).append(f"( {name} {pin} )")
        lines = []
        for net, pins in nets.items():
            kind = {"VDD": "POWER", "VSS": "GROUND"}.get(net[-3:], "SIGNAL")
            lines.append(f"- {net} {' '.join(pins)} + USE {kind} ;")
        (directory / "4_cts.def").write_text("\n".join([
            "DESIGN tiny ;", "UNITS DISTANCE MICRONS 2000 ;", "DIEAREA ( 0 0 ) ( 10000 10000 ) ;",
            f"COMPONENTS {len(comps)} ;", *comps, "END COMPONENTS", "PINS 2 ;",
            "- A + NET A + DIRECTION INPUT + PORT + LAYER M3 ( 0 0 ) ( 2 2 ) + PLACED ( 2 3 ) N ;",
            "- Z + NET Z + DIRECTION OUTPUT + PORT + LAYER M3_m ( 0 0 ) ( 2 2 ) + PLACED ( 3 4 ) N ;",
            "END PINS", f"NETS {len(nets)} ;", *lines, "END NETS", "END DESIGN"]))
        (directory / "4_cts.v").write_text("\n".join(
            ["module tiny (input A, output Z);", "wire n,n1,n2;", *gates, "endmodule"]))
        (directory / "4_cts.sdc").write_text("current_design tiny\n")
        if directory == self.new:
            rows = list(self.rows)
            for row in self.rows:
                kind, name, *_ = row.split()
                if kind not in {"buffer", "resize", "clone"}:
                    continue
                tier = "TOP" if cells[name][0].endswith("_upper") else "BOT"
                for pin in ("VDD", "VSS"):
                    rows.append(f"pg {name} {pin} {tier}_{pin}")
            (directory / "repair_cells.tsv").write_text("".join(row.replace(" ", "\t") + "\n" for row in rows))

    def check(self):
        return validate_repair(self.old, self.new, [self.lib])

    def test_chain_and_same_function_resize(self):
        self.write(self.new, self.cells)
        report = self.check()
        self.assertEqual((report["buffers"], report["resized"], report["mixed_nets"]), (2, 1, 1))
        self.assertTrue(report["sdc_unchanged"])
        self.assertEqual(report["formal_equivalence"], "not_run")

    def test_reject_unverified_or_nonbuffer_insertions(self):
        self.write(self.new, self.cells)
        manifest = self.new / "repair_cells.tsv"
        text = manifest.read_text()
        for broken in (text.replace("buffer\ta\tBUF_X1_bottom\tA\tZ\n", ""),
                       text.replace("resize\tu\tBUF_X1_bottom\tBUF_X2_bottom\n", ""),
                       text.replace("driver\tPIN\tA\n", ""),
                       text.replace("driver\ta\tZ", "driver\tb\tA"),
                       text.replace("pg\ta\tVDD\tBOT_VDD\n", ""),
                       text + "buffer\ta\tBUF_X1_bottom\tA\tZ\n", text + "unsupported\tname\n"):
            with self.subTest(text=broken):
                manifest.write_text(broken)
                with self.assertRaises(ValueError):
                    self.check()
        self.cells["b"] = ("INV_X1_bottom", "n1", "n2")
        self.rows[2] = "buffer b INV_X1_bottom A Z"
        self.write(self.new, self.cells)
        with self.assertRaisesRegex(ValueError, "non-inverting"):
            self.check()

    def test_invalid_master_change_even_with_manifest(self):
        for master, expected in [("INV_X1_bottom", "logical function"), ("BUF_X1_upper", "Changed die"),
                                 ("UNLISTED_bottom", "Missing Liberty")]:
            with self.subTest(master=master):
                self.cells["u"] = (master, "n2", "n")
                self.rows[0] = "resize u BUF_X1_bottom " + master
                self.write(self.new, self.cells)
                with self.assertRaisesRegex(ValueError, expected):
                    self.check()

    def test_reject_changed_endpoints_dangling_outputs_and_crossings(self):
        for instance, node, expected in [
            ("v", ("BUF_X1_upper", "A", "Z"), "Merged original|Split original"),
            ("u", ("BUF_X2_bottom", "n1", "n"), "Invalid output"),
            ("b", ("BUF_X1_upper", "n1", "n2"), "Cross-die"),
        ]:
            with self.subTest(instance=instance, node=node):
                rows = self.rows.copy()
                if instance == "b":
                    self.rows[2] = "buffer b BUF_X1_upper A Z"
                self.write(self.new, {**self.cells, instance: node})
                with self.assertRaisesRegex(ValueError, expected):
                    self.check()
                self.rows = rows

    def test_reject_cycle_even_if_original_terminals_still_connected(self):
        self.cells["u"] = ("BUF_X2_bottom", "A", "n")
        self.cells["a"] = ("BUF_X1_bottom", "n2", "n1")
        self.rows[3] = "driver b Z"
        self.write(self.new, self.cells)
        with self.assertRaisesRegex(ValueError, "Buffer cycle"):
            self.check()

    def test_reject_byte_changes_and_lost_pg(self):
        for filename, old, new, message in [
            ("4_cts.sdc", b"tiny\n", b"tiny\r\n", "SDC changed"),
            ("4_cts.def", b"( v VDD )", b"", "PG connection"),
            ("4_cts.def", b"( b VDD )", b"", "Manifest PG"),
            ("4_cts.v", b".A(n2)", b".A(n1)", "DEF/Verilog connectivity"),
        ]:
            with self.subTest(filename=filename, message=message):
                self.write(self.new, self.cells)
                path = self.new / filename
                self.assertIn(old, path.read_bytes())
                path.write_bytes(path.read_bytes().replace(old, new))
                with self.assertRaisesRegex(ValueError, message):
                    self.check()

    def test_mixed_net_allows_receiver_buffer_and_renaming(self):
        self.rows = ["buffer rx BUF_X1_upper A Z", "driver u Z"]
        self.write(self.new, {"u": ("BUF_X1_bottom", "A", "n1"),
                              "rx": ("BUF_X1_upper", "n1", "n2"),
                              "v": ("BUF_X1_upper", "n2", "Z")})
        result = self.check()
        self.assertEqual((result["buffers"], result["mixed_nets_after"]), (1, 1))
        manifest = self.new / "repair_cells.tsv"
        manifest.write_text(manifest.read_text().replace("driver\tu\tZ", "driver\trx\tA"))
        with self.assertRaisesRegex(ValueError, "Invalid upstream driver"):
            self.check()

    def test_mixed_fanout_can_create_new_cross_die_nets(self):
        old = {"u": ("BUF_X1_bottom", "A", "n"),
               "v": ("BUF_X1_upper", "n", "Z"),
               "w": ("BUF_X1_upper", "n", "n2")}
        self.write(self.old, old)
        self.rows = ["buffer tx BUF_X1_bottom A Z", "driver u Z"]
        self.write(self.new, {**old, "tx": ("BUF_X1_bottom", "n", "n1"),
                              "w": ("BUF_X1_upper", "n1", "n2")})
        result = self.check()
        self.assertEqual((result["mixed_nets"], result["mixed_nets_after"]), (1, 2))

    def test_remove_only_verified_buffers(self):
        for cell in ("BUF_X1_bottom", "INV_X1_bottom"):
            self.write(self.old, {"u": ("BUF_X1_bottom", "A", "n"),
                                  "cut": (cell, "n", "n1"),
                                  "v": ("BUF_X1_upper", "n1", "Z")})
            self.rows = [f"remove cut {cell} A Z"]
            self.write(self.new, {"u": ("BUF_X1_bottom", "A", "n1"),
                                  "v": ("BUF_X1_upper", "n1", "Z")})
            if cell.startswith("INV"):
                with self.assertRaisesRegex(ValueError, "non-inverting"):
                    self.check()
            else:
                self.assertEqual(self.check()["removed_buffers"], 1)

    def test_verified_clone_with_repeated_input_sources(self):
        for cell in ("BUF_X1_bottom", "INV_X1_bottom"):
            old = {"u": (cell, "A", "n"), "other": (cell, "A", "n1"),
                   "v": ("BUF_X1_upper", "n", "Z"), "tap": ("BUF_X1_upper", "n", "n2")}
            self.write(self.old, old)
            self.rows = (["clone copy " + cell] if cell.startswith("INV")
                         else ["buffer copy BUF_X1_bottom A Z", "driver PIN A"])
            self.write(self.new, {**old, "copy": (cell, "A", "copy_out"),
                                  "v": ("BUF_X1_upper", "copy_out", "Z")})
            self.assertEqual(self.check()["clones"], int(cell.startswith("INV")))
            self.write(self.new, {**old, "copy": (cell, "n1", "copy_out"),
                                  "v": ("BUF_X1_upper", "copy_out", "Z")})
            with self.assertRaises(ValueError):
                self.check()

    def test_permutation_must_preserve_each_output(self):
        lib = self.lib.read_text().rstrip()[:-1]
        for function in ("A & B", "A & !B"):
            self.lib.write_text(lib + '\ncell (G_bottom) { pin (A) {direction : input;} '
                                'pin (B) {direction : input;} pin (Z) {direction : output; '
                                f'function : "{function}";}} }}\n}}\n')
            old = {"u": ("INV_X1_bottom", "A", "n"), "v": ("BUF_X1_upper", "n1", "Z"),
                   "g": ("G_bottom", {"A": "A", "B": "n"}, "n1")}
            self.rows = []
            self.write(self.old, old)
            self.write(self.new, {**old, "g": ("G_bottom", {"A": "n", "B": "A"}, "n1")})
            if "!" in function:
                with self.assertRaisesRegex(ValueError, "inequivalent pin swap"):
                    self.check()
            else:
                self.assertEqual(self.check()["swapped_instances"], 1)

    def test_parallel_buffer_clone_and_pin_swap_on_same_load(self):
        lib = self.lib.read_text().rstrip()[:-1]
        self.lib.write_text(lib + '\ncell (AND_bottom) { pin (A) {direction : input;} '
                            'pin (B) {direction : input;} pin (Z) {direction : output; '
                            'function : "A B";} }\n}\n')
        old = {"orig": ("BUF_X1_bottom", "A", "n"),
               "tap": ("BUF_X1_bottom", "n", "n2"),
               "g": ("AND_bottom", {"A": "n", "B": "A"}, "n1"),
               "v": ("BUF_X1_upper", "n1", "Z")}
        self.write(self.old, old)
        self.rows = ["buffer c BUF_X2_bottom A Z", "driver PIN A"]
        self.write(self.new, {**old, "c": ("BUF_X2_bottom", "A", "branch"),
                              "g": ("AND_bottom", {"A": "A", "B": "branch"}, "n1")})
        self.assertEqual(self.check()["swapped_instances"], 1)

    def test_sequential_resize_requires_same_state_and_clock(self):
        lib = self.lib.read_text().rstrip()[:-1]
        for strength, clock in enumerate(("C", "C", "!C")):
            lib += (f'\ncell (FF{strength}_bottom) {{ ff (IQ,IQN) {{ clocked_on : "{clock}"; '
                    'next_state : "A"; } pin (A) {direction : input;} pin (C) {direction : input;} '
                    'pin (Z) {direction : output; function : "IQ";} }')
        self.lib.write_text(lib + '\n}\n')
        old = {"u": ("FF0_bottom", {"A": "A", "C": "A"}, "n"),
               "v": ("BUF_X1_upper", "n", "Z")}
        self.write(self.old, old)
        for strength in (1, 2):
            master = f"FF{strength}_bottom"
            self.rows = [f"resize u FF0_bottom {master}"]
            self.write(self.new, {**old, "u": (master, {"A": "A", "C": "A"}, "n")})
            if strength == 1:
                self.assertEqual(self.check()["resized"], 1)
            else:
                with self.assertRaisesRegex(ValueError, "logical function"):
                    self.check()
