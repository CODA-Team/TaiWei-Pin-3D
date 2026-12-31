"""Fixed physical HBT pins in a single F3DGR detailed-routing database."""
import copy
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts_3droute"))
from contract import ContractError
from assemble import check_stack_subnet, encode_patch_segments, landing_endpoint
from stack_input import (MASTER, check_stack_hbts, stack_instances, stack_layers,
                         stack_landing_pads, stack_net_name, write_hbt_lef)


def named(name):
    return Mock(getName=Mock(return_value=name))


def geometry(layer, box):
    rect = Mock()
    rect.xMin.return_value, rect.xMax.return_value, rect.yMin.return_value, rect.yMax.return_value = box
    return named(layer), rect


class StackInputTests(unittest.TestCase):
    def setUp(self):
        self.metadata = {
            "dbu": 1000,
            "profile": {"bottom_layers": ["M1", "M2", "M8", "M9", "M10"],
                        "top_layers": ["M6_m", "M2_m", "M1_m"],
                        "bottom_access_stack": ["via8_0", "via9_0"]},
            "via_boxes": [["hb_layer", [-16, 16, -16, 16]],
                          ["M10", [-400, 400, -400, 400]],
                          ["M6_m", [-27, 27, -16, 16]],
                          ["M8", [-200, 200, -200, 200]]]}
        self.subnets = [{"name": "data[0]", "die": die, "pins": [[die, 0], [8, -1]]}
                        for die in (0, 1)]
        self.plan = {"parents": [{"index": 3, "subnets": self.subnets}],
                     "terminals": [{"id": 8, "position": [1500, 3200]}]}

    def test_distinct_names_and_asymmetric_landing_pins(self):
        self.assertNotEqual(*map(stack_net_name, self.subnets))
        bottom, top = stack_layers(self.metadata["profile"])
        self.assertEqual((bottom[-1], top[0]), ("M8", "M6_m"))
        record = stack_instances(self.metadata, self.plan)["8"]
        self.assertEqual(record["origin"], [1300, 3000])
        self.assertEqual(record["pins"], {
            "BOT": {"net": "__PIN3D_B_data[0]", "layer": "M8",
                    "boxes": [[1300, 1700, 3000, 3400]]},
            "TOP": {"net": "__PIN3D_T_data[0]", "layer": "M6_m",
                    "boxes": [[1473, 1527, 3184, 3216]]}})

    def test_lef_exposes_only_actual_routing_access(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "hbt.lef"
            write_hbt_lef(path, self.metadata)
            lef = path.read_text()
        self.assertIn("SIZE 0.4 BY 0.4 ;", lef)
        self.assertIn("LAYER M8 ;\n        RECT 0 0 0.4 0.4 ;", lef)
        self.assertIn("LAYER M6_m ;\n        RECT 0.173 0.184 0.227 0.216 ;", lef)
        self.assertNotIn("M10", lef)
        self.assertNotIn("hb_layer", lef)

    def test_no_reserved_layers_keeps_interface(self):
        del self.metadata["profile"]["bottom_access_stack"]
        self.assertEqual(stack_instances(self.metadata, self.plan)["8"]["pins"]["BOT"]["layer"], "M10")

    def test_min_area_reserved_in_the_abstract_on_both_directions(self):
        tech = Mock()
        tech.getManufacturingGrid.return_value = 1
        layer = tech.findLayer.return_value
        layer.getWidth.return_value = 32
        layer.getArea.return_value = 0.0021875
        layer.getDirection.return_value = "HORIZONTAL"
        pads = stack_landing_pads(tech, self.metadata["profile"], self.metadata["via_boxes"], 1000)
        self.assertEqual(pads, {"M6_m": [-35, 35, -16, 16]})
        self.metadata["stack_landing_pads"] = pads
        record = stack_instances(self.metadata, self.plan)["8"]
        self.assertEqual(record["pins"]["TOP"]["boxes"], [[1465, 1535, 3184, 3216]])
        layer.getDirection.return_value = "VERTICAL"
        self.metadata["via_boxes"][2][1] = [-16, 16, -27, 27]
        self.assertEqual(stack_landing_pads(tech, self.metadata["profile"], self.metadata["via_boxes"], 1000),
                         {"M6_m": [-16, 16, -35, 35]})

    def test_only_extend_wire_flushed_against_the_same_landing(self):
        pads = [((100, 300), [60, 140, 260, 340])]
        for end, other in [((60, 300, 0), (10, 300)), ((140, 300, 0), (150, 300)),
                           ((100, 260, 0), (100, 210)), ((100, 340, 0), (100, 410))]:
            self.assertEqual(landing_endpoint(end, other, 80, pads), (100, 300, 0))
        for end, other, width in [((60, 300), (10, 300), 80), ((59, 300, 0), (10, 300), 80),
                                  ((60, 300, 0), (80, 300), 80), ((60, 300, 0), (10, 300), 82),
                                  ((60, 305, 0), (10, 305), 80), ((60, 300, 1), (10, 300), 80)]:
            self.assertEqual(landing_endpoint(end, other, width, pads), end)

    def test_net_swap_or_rule_loss_are_rejected(self):
        net = named("__PIN3D_B_data[0]")
        net.getSigType.return_value = "CLOCK"
        net.isSpecial.return_value = False
        net.getNonDefaultRule.return_value = named("clk_rule")
        pin = Mock()
        pin.getInst.return_value = named("H8")
        pin.getMTerm.return_value = named("BOT")
        net.getITerms.return_value = [pin]
        net.getBTerms.return_value = [named("in")]
        args = (net, self.subnets[0], {"sig_type": "CLOCK", "ndr": "clk_rule"},
                {"0:0": {"kind": "bterm", "name": "in", "die": 0}}, {"8": {"name": "H8"}})
        check_stack_subnet(*args)
        net.getNonDefaultRule.return_value = None
        with self.assertRaisesRegex(ContractError, "NDR"):
            check_stack_subnet(*args)
        net.getBTerms.return_value = [named("out")]
        with self.assertRaisesRegex(ContractError, "connectivity"):
            check_stack_subnet(*args)

    def test_junction_patch_requires_same_net_layer_width_and_complete_coverage(self):
        tech = Mock()
        layers = [named("M2"), named("M3")]
        for layer in layers:
            layer.getWidth.return_value = 18
            layer.getType.return_value = "ROUTING"
        tech.getLayers.return_value = layers
        paths = ("      + ROUTED M2 ( 225 3861 ) ( 1701 * )\n"
                 "      NEW M2 ( 1701 3861 ) ( 2025 * )\n")
        patch = "      NEW M2 ( 1701 3861 ) RECT ( -23 -9 0 9 ) ;\n"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/"check.def"
            for text, expected in [
                (paths + patch, 1),
                (paths + patch.replace("-23", "-1477"), 0),
                (paths + patch.replace("M2", "M3"), 0),
                (paths + patch.replace("-9 0 9", "-10 0 10"), 0),
                (paths.split("      NEW")[0] + patch, 0),
                (paths + " ;\n    - other ( PIN Y )\n" + patch, 0),
                ("      + NONDEFAULTRULE rule\n" + paths + patch, 0),
            ]:
                with self.subTest(text=text):
                    data = "NETS 1 ;\n    - net ( PIN X )\n" + text + "END NETS\n"
                    path.write_text(data)
                    result = encode_patch_segments(path, tech, stack=True)
                    self.assertEqual(result["covered_at_junction"], expected)
                    self.assertIn(";", path.read_text().split("PIN X")[1].split("END NETS")[0])
                    path.write_text(data)
                    self.assertNotIn("covered_at_junction", encode_patch_segments(path, tech))

    def test_reject_missing_landing(self):
        self.metadata["via_boxes"].pop()
        with self.assertRaisesRegex(ContractError, "landing on M8"):
            stack_instances(self.metadata, self.plan)

    def test_duplicate_subnet_or_hbt_connection(self):
        extra = dict(self.subnets[0])
        self.subnets.append(extra)
        with self.assertRaisesRegex(ContractError, "Duplicate physical stack subnet"):
            stack_instances(self.metadata, self.plan)
        extra["name"] = "other"
        with self.assertRaisesRegex(ContractError, "Multiple connections"):
            stack_instances(self.metadata, self.plan)
        del self.subnets[1:]
        with self.assertRaisesRegex(ContractError, "both dies"):
            stack_instances(self.metadata, self.plan)

    def test_reloaded_stack_requires_exact_hbt_instances_and_connections(self):
        instances = stack_instances(self.metadata, self.plan)
        manifest = {"hbt_master": MASTER, "hbt_instances": instances, "terminal_owners": {"8": 3}}
        entry = instances["8"]
        inst = named(entry["name"])
        inst.getMaster.return_value = named(MASTER)
        inst.getOrigin.return_value = tuple(entry["origin"])
        inst.getOrient.return_value = "R0"
        inst.getPlacementStatus.return_value = "FIRM"
        pins = {}
        for name, pin in entry["pins"].items():
            term = named(name)
            term.getNet.return_value = named(pin["net"])
            term.getGeometries.return_value = [geometry(pin["layer"], b) for b in pin["boxes"]]
            pins[name] = term
        inst.findITerm.side_effect = pins.get
        inst.getITerms.return_value = list(pins.values())
        block = Mock()
        block.getInsts.return_value = [inst]
        block.findInst.return_value = inst

        def check(data=manifest):
            check_stack_hbts(block, self.metadata, self.plan, data)

        check()
        with self.assertRaisesRegex(ContractError, "parent net"):
            check(dict(manifest, terminal_owners={"8": 4}))
        forged = copy.deepcopy(manifest)
        forged["hbt_instances"]["8"]["position"][1] += 1
        with self.assertRaisesRegex(ContractError, "manifest"):
            check(forged)
        for method, value, reason in [
                (block.getInsts, [], "Missing"),
                (inst.getOrigin, (1301, 3000), "Moved"),
                (inst.getPlacementStatus, "PLACED", "unfixed"),
                (pins["BOT"].getNet, pins["TOP"].getNet(), "connectivity"),
                (pins["TOP"].getGeometries, [geometry("M6_m", [1474, 1527, 3184, 3216])], "geometry")]:
            with self.subTest(reason=reason):
                original = method.return_value
                method.return_value = value
                with self.assertRaisesRegex(ContractError, reason):
                    check()
                method.return_value = original


if __name__ == "__main__":
    unittest.main()
