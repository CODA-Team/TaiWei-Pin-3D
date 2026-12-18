"""Exercise anchor mapping without a commercial tool or any private inputs."""

import json
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase, main

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts_cadence" / "pin_access"))
from anchors import (check_pin_access, compare_anchors, dbu_numbers, drc_counts, drc_markers,
                     endpoint_aliases, harvest_pins)
from stack import LAYER, reverse_lef, reverse_via
from views import check_layers, clock_routing_input, prepare, read_profile, reverse_def


class AnchorMappingTest(TestCase):
    def test_heterogeneous_views_preserve_masters_supplies_and_constraints(self):
        tech = """LAYER high
  TYPE ROUTING ;
END high
LAYER cut
  TYPE CUT ;
END cut
LAYER low
  TYPE ROUTING ;
END low
"""
        profile = {"upper_suffix": "_top", "lower_suffix": "_base", "pin_layers": ["low"],
                   "cuts": {"cut": {"def_layer": "high"}}, "precheck_layers": ["low", "cut"]}
        source = """COMPONENTS 2 ;
- a large_base + FIXED ( 700 30 ) FS ;
- b small_top + PLACED ( 0 0 ) N ;
END COMPONENTS
SPECIALNETS 1 ;
- pg + ROUTED high 200 + SHAPE RING ( 0 0 ) ( * 30 ) ;
END SPECIALNETS
NETS 0 ;
END NETS
"""
        with TemporaryDirectory() as tmp:
            work = Path(tmp)
            active = work / "override.lef"
            active.write_text(tech)
            path = work / "profile.json"
            path.write_text(json.dumps(profile))
            for ext, text in (("def", source), ("v", "large_base a ();\nsmall_top b ();\n"),
                              ("sdc", "set_dont_touch small_top\n")):
                (work / f"4_cts.{ext}").write_text(text)
            prepare(work, work, path, tech_lef=active)
            self.assertEqual((work / "harvest.options").read_text().split(), ["inherit", "0", "0"])
            self.assertEqual(active.read_text(), tech)
            self.assertEqual((work / "route.lef.path").read_text().strip(), str(active.resolve()))
            flipped = Path((work / "harvest.lef.path").read_text().strip()).read_text()
            self.assertEqual([x[1] for x in LAYER.finditer(flipped)], ["low", "cut", "high"])
            for file in work.glob("4_cts.*"):
                self.assertEqual((work / "flip" / file.name).read_bytes(), file.read_bytes())
            path.write_text(json.dumps(dict(profile, typo=True)))
            with self.assertRaisesRegex(ValueError, "Unknown pin access fields"):
                read_profile(path)
            with self.assertRaisesRegex(ValueError, "Unknown pin"):
                check_layers(tech, dict(profile, additional_pin_layers=["unknown"]))
            with self.assertRaisesRegex(ValueError, "Invalid DEF anchor"):
                check_layers(tech, dict(profile, cuts={"cut": {"def_layer": "cut"}}))

    def test_stack_reverses_z_and_directional_rules_only(self):
        text = """PROPERTYDEFINITIONS
  LIBRARY LEF58_MAXVIASTACK STRING "MAXVIASTACK 3 NOSINGLE RANGE metalA metalB ;" ;
END PROPERTYDEFINITIONS
LAYER metalA
  TYPE ROUTING ;
  HEIGHT 0.1 ;
  THICKNESS 0.2 ;
  MINIMUMCUT 2 WIDTH 0.3 FROMABOVE ;
END metalA
LAYER v
  TYPE CUT ;
  ENCLOSURE BELOW 0.1 0.2 ;
END v
LAYER metalB
  TYPE ROUTING ;
  HEIGHT 0.5 ;
  THICKNESS 0.4 ;
END metalB
VIA native DEFAULT
  LAYER v ; RECT -1 -2 1 2 ;
END native
"""
        rev = reverse_lef(text)
        self.assertIn("RANGE metalB metalA", rev)
        self.assertIn("ENCLOSURE ABOVE 0.1 0.2", rev)
        self.assertIn("FROMBELOW", rev)
        self.assertIn("HEIGHT 0.7 ;", rev)
        self.assertEqual(reverse_lef(rev).split(), text.split())
        self.assertEqual(reverse_lef(text, "die").count("HEIGHT 0.5 ;"), 1)
        with self.assertRaisesRegex(ValueError, "Nonmonotone"):
            reverse_lef(text.replace("HEIGHT 0.5", "HEIGHT 0.2"))
        with self.assertRaisesRegex(ValueError, "alternating"):
            reverse_lef(text.replace("TYPE CUT", "TYPE ROUTING"))

    def test_inter_cut_table_changes_owner_and_rejects_asymmetry(self):
        text = """LAYER A
 TYPE ROUTING ;
END A
LAYER X
 TYPE CUT ;
END X
LAYER B
 TYPE ROUTING ;
END B
LAYER Y
 TYPE CUT ;
 PROPERTY LEF58_SPACINGTABLE "SPACINGTABLE LAYER X PRL 0
 CUTCLASS big small
 big 1 2 3 4
 small 3 4 5 6 ;" ;
END Y
LAYER C
 TYPE ROUTING ;
END C
"""
        rev = reverse_lef(text)
        self.assertIn("SPACINGTABLE LAYER Y", rev.split("LAYER X\n")[1].split("END X")[0])
        self.assertEqual(reverse_lef(rev).split(), text.split())
        with self.assertRaisesRegex(ValueError, "Asymmetric"):
            reverse_lef(text.replace("small 3 4", "small 3 5"))

    def test_public_stacks_keep_all_vias_and_reverse_once(self):
        root = Path(__file__).resolve().parents[3] / "platforms"
        for tech in ("nangate45_3D", "asap7_3D", "asap7_nangate45_3D"):
            with self.subTest(platform=tech):
                profile = read_profile(root / tech / "pin_access/profile.json")
                text = (root / tech / "lef" / f"{tech}.lef").read_text()
                check_layers(text, profile)
                rev = reverse_lef(text, profile.get("height_reference", "stack"))
                self.assertEqual([x[1] for x in LAYER.finditer(rev)], [x[1] for x in LAYER.finditer(text)][::-1])
                self.assertEqual(text.split("\nVIA ", 1)[1], rev.split("\nVIA ", 1)[1])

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
        mirrored = reverse_def(source)
        self.assertIn("+ VIARULE vr + LAYERS right cut left + ENCLOSURE 3 4 1 2", mirrored)
        self.assertIn("+ OFFSET 7 8 -1 -2 + ORIGIN 10 20", mirrored)
        self.assertEqual(reverse_def(mirrored), source)
        explicit = " + RECT A ( 1 2 ) ( 3 4 ) + RECT X ( 0 1 ) ( 1 2 ) + RECT B ( 2 3 ) ( 6 7 ) "
        self.assertEqual(reverse_via(explicit, "X"), explicit)
        with self.assertRaisesRegex(ValueError, "Malformed"):
            reverse_def(source.replace("OFFSET -1 -2", "OFFSET -2"))

    def test_extra_pin_layers_only_apply_when_present(self):
        with TemporaryDirectory() as tmp:
            prefix = Path(tmp) / "harvest"
            profile = {"pin_layers": ["local"], "additional_pin_layers": ["ram_access"]}
            header = "net\tinstance\tpin\tlayer\trect\n"
            pins = prefix.with_suffix(".pins.tsv")
            cell = "n\tu1\tA\tlocal\t0 0 1 1\n"
            pins.write_text(header + cell)
            _, layers = harvest_pins(prefix, 100, profile)
            self.assertEqual(layers, {"local"})
            pins.write_text(header + cell + "n\tmem\tQ\tram_access\t1 2 3 4\n")
            targets, layers = harvest_pins(prefix, 100, profile)
            self.assertEqual(layers, {"local", "ram_access"})
            self.assertEqual(targets["n", "mem", "Q"], {("ram_access", (100, 200, 300, 400))})
            prefix.with_suffix(".vias.tsv").write_text("net\tmaster\n")
            wire = prefix.with_suffix(".wires.tsv")
            wire.write_text("net\tlayer\trect\nn\tlocal\t0 0 1 1\nother\tram_access\t1 2 3 4\n")
            report = {}
            check_pin_access(prefix, targets, 100, report, layers, {"n": {("u1", "A"), ("mem", "Q")}})
            self.assertEqual(report["missing_pins"], [("n", "mem", "Q")])
            wire.write_text(wire.read_text().replace("other", "n"))
            check_pin_access(prefix, targets, 100, report, layers, {"n": {("u1", "A"), ("mem", "Q")}})
            self.assertEqual(report["accessed_pins"], 2)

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

    def test_drc_rule_whitespace_preserves_cut_spacing_and_totals(self):
        with TemporaryDirectory() as tmp:
            prefix = Path(tmp) / "injected"
            report = prefix.with_suffix(".all.rpt")
            report.write_text(
                "CUTSPACING: ( Same Layer Cut\tSpacing\tin Via Master Definition\t) Special Wire of Net p  ( V3 )\n"
                "Bounds : ( 0, 0 ) ( 1, 1 )\n"
                "SHORT: ( Metal Short ) Regular Wire of Net n  ( M1 )\n"
                "Bounds : ( 2, 2 ) ( 3, 3 )\n  Total Violations : 2 Viols.\n"
            )
            prefix.with_suffix(".signals.rpt").write_text("No DRC violations were found\n")
            self.assertEqual(drc_counts(prefix, {"M1"})["all"], {"total": 2, "checked_layers": 1})
            self.assertEqual(drc_counts(prefix, {"M1"}, check_cut_spacing=True)["all"]["checked_layers"], 2)
            report.write_text(report.read_text().replace(": 2 Viols.", ": 3 Viols."))
            with self.assertRaisesRegex(ValueError, "parsed 2, expected 3"):
                drc_markers(report)
            report.write_text("SHORT: ( Metal Short ) Wire of Net n  ( M1 )\nTotal Violations : 1 Viols.\n")
            with self.assertRaisesRegex(ValueError, "Missing marker bounds"):
                drc_markers(report)

    def test_coordinate_must_be_representable_in_def(self):
        self.assertEqual(dbu_numbers("0.001 -0.003", 1000), (1, -3))
        with self.assertRaisesRegex(ValueError, "Off-DBU"):
            dbu_numbers("0.0015", 1000)


if __name__ == "__main__":
    main()
