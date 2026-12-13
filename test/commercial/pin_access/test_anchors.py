"""Exercise anchor mapping without a commercial tool or platform assets."""

import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase, main

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts_cadence" / "pin_access"))
from anchors import check_pin_access, compare_anchors, dbu_numbers, endpoint_aliases, transpose_via
from views import clock_routing_input, prepare, read_profile, records, section


class AnchorMappingTest(TestCase):
    def test_shared_technology_and_indexed_vias(self):
        root = Path(__file__).resolve().parents[3] / "platforms/nangate45_3D"
        path = root / "pin_access/profile.json"
        profile = read_profile(path)
        tech = root / "lef/nangate45_3D.lef"
        text = tech.read_text()
        for i in range(9):
            via = f"via1_{i}"
            mapped = profile["via_map"][via]
            self.assertIn(f"VIA {via} DEFAULT\n", text)
            source = text.split(f"VIA {via} DEFAULT\n")[1].split(f"END {via}\n")[0]
            for a, b in profile["layers"].items():
                source = source.replace(f"LAYER {a} ;", f"LAYER {b} ;")
            self.assertIn(f"VIA {mapped} DEFAULT\n{source}END {mapped}\n", text)

        with TemporaryDirectory() as tmp:
            work = Path(tmp)
            active = work / "override.lef"
            active.write_text(text)
            (work / "4_cts.def").write_text("""COMPONENTS 1 ;
- u cell_upper + PLACED ( 0 0 ) N ;
END COMPONENTS
SPECIALNETS 0 ;
END SPECIALNETS
NETS 0 ;
END NETS
""")
            (work / "4_cts.v").write_text("cell_upper u ();\n")
            (work / "4_cts.sdc").touch()
            prepare(work, work, path, tech_lef=active)
            for stage in ("harvest", "route"):
                self.assertEqual((work / f"{stage}.lef.path").read_text().strip(), str(active.resolve()))
            self.assertEqual(active.read_text(), text)

    def test_net_reuse_requires_exact_pin_and_port_endpoints(self):
        source = """
NETS 1 ;
- reused ( inst\\[0\\] in ) ( PIN out\\[2\\] ) ;
END NETS
"""
        target = """
NETS 2 ;
- reused ( inst[0] out ) ( PIN out[2] ) ;
- original ( PIN out[2] ) ( inst[0] in ) ;
END NETS
"""
        self.assertEqual(endpoint_aliases(source, target, ["reused"]), {"reused": "original"})
        ambiguous = target.replace("NETS 2", "NETS 3").replace(
            "END NETS", "- alias ( inst[0] in ) ( PIN out[2] ) ;\nEND NETS"
        )
        with self.assertRaisesRegex(ValueError, "Ambiguous or missing"):
            endpoint_aliases(source, ambiguous, ["reused"])

    def test_reroute_only_clock_wires_and_preserve_constraints(self):
        original = """SPECIALNETS 1 ;
- pg + FIXED M1 ( 1 2 ) ( 3 4 ) ;
END SPECIALNETS
NETS 2 ;
- clk ( PIN c ) ( ff CK ) + NONDEFAULTRULE wide
  + FIXED M3 ( 1 2 ) ( 2 3 )
    NEW M4 ( 2 3 ) v3
  + USE CLOCK + WEIGHT 10 ;
- data ( PIN in ) ( ff D ) + FIXED M2 ( 2 7 ) ( 3 6 ) ;
END NETS
"""
        result, count = clock_routing_input(original)
        self.assertEqual(count, 1)
        self.assertNotIn("FIXED M3", result)
        self.assertNotIn("NEW M4", result)
        self.assertIn("NONDEFAULTRULE wide", result)
        self.assertIn("+ USE CLOCK + WEIGHT 10", result)
        self.assertIn("+ FIXED M2", result)
        self.assertIn("+ FIXED M1", result)
        self.assertEqual(clock_routing_input(result), (result, 0))

    def test_only_single_terminal_nets_are_exempt_from_access(self):
        with TemporaryDirectory() as tmp:
            prefix = Path(tmp) / "harvest"
            prefix.with_suffix(".vias.tsv").write_text("net\tmaster\n")
            prefix.with_suffix(".wires.tsv").write_text("net\tlayer\trect\n")
            pins = {("n", "ff", "QN"): set(), ("UNCONNECTED", "ff", "Q"): set()}
            connections = {"n": {("ff", "QN")}, "UNCONNECTED": {("ff", "Q"), ("PIN", "out")}}
            report = {}
            check_pin_access(prefix, pins, 100, report, {"M1"}, connections)
            self.assertEqual(report["target_pins"], 1)
            self.assertEqual(report["missing_pins"], [("UNCONNECTED", "ff", "Q")])
            self.assertEqual(report["single_terminal_pins"], [("n", "ff", "QN")])
            with self.assertRaisesRegex(ValueError, "Pin absent"):
                check_pin_access(prefix, pins, 100, report, {"M1"}, {})

    def test_flip_generated_via_mirrors_enclosure_and_offset(self):
        source = """
VIAS 1 ;
- v1 + VIARULE vr + LAYERS left cut right + ENCLOSURE 1 2 3 4
  + OFFSET -1 -2 7 8 + ORIGIN 10 20 ;
END VIAS
"""
        entry, = records(section(source, "VIAS"))
        mirrored = transpose_via(entry, "v1_up", {
            "layers": {"left": "high", "cut": "cut_up", "right": "low"},
            "via_suffix": "_up",
        }, "cut")
        self.assertIn("+ VIARULE vr_up + LAYERS low cut_up high + ENCLOSURE 3 4 1 2", mirrored)
        self.assertIn("+ OFFSET 7 8 -1 -2 + ORIGIN 10 20", mirrored)

    def test_same_cut_coordinate_on_other_net_is_a_collision(self):
        with TemporaryDirectory() as tmp:
            prefix = Path(tmp) / "injected"
            prefix.with_suffix(".vias.tsv").write_text(
                "net\tmaster\tpoint\tstatus\tbot_layer\tbot_rects\tcut_layer\tcut_rects\ttop_layer\ttop_rects\n"
                "n\tv\t0.1 0.2\tfixed\tL\t0 0 0.2 0.4\tC\t0 0 0.2 0.4\tU\t0 0 0.2 0.4\n"
                "other\tv\t0.1 0.2\tfixed\tL\t0 0 0.2 0.4\tC\t0 0 0.2 0.4\tU\t0 0 0.2 0.4\n"
            )
            anchor = {"net": "n", "master": "v", "point": [10, 20], "cut": "C",
                      "geometry": {layer: [[0, 0, 20, 40]] for layer in "LCU"}}
            report = compare_anchors(prefix, [anchor], 100, {})
            self.assertEqual(report["fixed_exact"], 0)
            self.assertEqual(report["changed"][0]["reason"], "multiple_vias")

    def test_coordinate_must_be_representable_in_def(self):
        self.assertEqual(dbu_numbers("0.001 -0.003", 1000), (1, -3))
        with self.assertRaisesRegex(ValueError, "Off-DBU"):
            dbu_numbers("0.0015", 1000)


if __name__ == "__main__":
    main()
