"""Fixed HBT ports and metal for split TritonRoute views."""
import copy
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import Mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts_3droute"))
from assemble import check_stack_subnet, landing_endpoint
from contract import ContractError
from odb_adapter import make_sites
from stack_input import check_split_hbts, stack_instances, stack_landing_pads


def named(name):
    obj = Mock()
    obj.getName.return_value = name
    return obj


def box(layer, coords):
    obj = Mock()
    obj.getTechLayer.return_value = named(layer)
    for method, coord in zip((obj.xMin, obj.xMax, obj.yMin, obj.yMax), coords):
        method.return_value = coord
    return obj


def port(entry, side):
    term = named(entry["name"])
    landing = entry["pins"][side]
    term.getNet.return_value = named(landing["net"])
    term.getIoType.return_value = "INOUT"
    pin = Mock()
    pin.getPlacementStatus.return_value = "FIRM"
    pin.getBoxes.return_value = [box(landing["layer"], coords) for coords in landing["boxes"]]
    term.getBPins.return_value = [pin]
    return term


class SplitLandingTests(unittest.TestCase):
    def setUp(self):
        self.profile = json.loads((ROOT / "platforms/asap7_nangate45_3D/f3dgr.json").read_text())
        self.meta = {"profile": self.profile, "dbu": 1000,
                     "via_boxes": [["hb_layer", [-16, 16, -16, 16]],
                                   ["M10", [-400, 400, -400, 400]],
                                   ["M6_m", [-27, 27, -16, 16]]]}
        self.plan = {"terminals": [{"id": 9, "position": [2095, 1488]}],
                     "parents": [{"index": 7, "subnets": [
                         {"name": "n", "die": d, "pins": [[d, 0], [9, -1]]} for d in (0, 1)]}]}
        self.tech = Mock()
        self.tech.getManufacturingGrid.return_value = 1
        self.layers = {}
        for layer, spacing, width, area, direction in (
                ("M10", 800, 800, 0, "VERTICAL"), ("M6_m", 32, 32, .0021875, "HORIZONTAL"),
                ("hb_layer", 968, 32, 0, "NONE"), ("V5_m", 32, 32, 0, "NONE")):
            record = self.layers[layer] = named(layer)
            record.getSpacing.return_value = spacing
            record.getWidth.return_value = width
            record.getArea.return_value = area
            record.getDirection.return_value = direction
        self.tech.findLayer.side_effect = self.layers.get
        self.meta["stack_landing_pads"] = stack_landing_pads(
            self.tech, self.profile, self.meta["via_boxes"], 1000)
        self.ports = stack_instances(self.meta, self.plan, split=True)
        self.manifest = {"terminal_owners": {"9": 7}, "hbt_ports": self.ports}

    def test_same_xy_and_local_layers_with_minimum_area_pad(self):
        hbt = self.ports["9"]
        self.assertEqual(hbt["name"], "__F3DGR_HBT_9")
        self.assertEqual(hbt["pins"]["BOT"], {"net": "n", "layer": "M10",
                                              "boxes": [[1695, 2495, 1088, 1888]]})
        self.assertEqual(hbt["pins"]["TOP"], {"net": "n", "layer": "M6_m",
                                              "boxes": [[2060, 2130, 1472, 1504]]})
        self.assertEqual(landing_endpoint((2060, 1488, 0), (2010, 1488), 32,
                                          [(hbt["position"], hbt["pins"]["TOP"]["boxes"][0])]),
                         (2095, 1488, 0))
        for die, side in enumerate(("BOT", "TOP")):
            block = Mock()
            block.getBTerms.return_value = [port(hbt, side), named("external")]
            check_split_hbts(block, self.meta, self.plan, self.manifest, die)
            with self.assertRaisesRegex(ContractError, "geometry"):
                check_split_hbts(block, self.meta, self.plan, self.manifest, 1-die)

    def test_reserved_lower_access_uses_m8_only_when_requested(self):
        self.profile["bottom_access_stack"] = ["via8_0", "via9_0"]
        self.meta["via_boxes"].append(["M8", [-200, 200, -200, 200]])
        pin = stack_instances(self.meta, self.plan, split=True)["9"]["pins"]["BOT"]
        self.assertEqual(pin, {"net": "n", "layer": "M8", "boxes": [[1895, 2295, 1288, 1688]]})

    def test_reloaded_port_must_match_geometry_owner_and_position(self):
        block = Mock()
        term = port(self.ports["9"], "TOP")
        block.getBTerms.return_value = [term]
        pin, = term.getBPins()
        def check(manifest=self.manifest):
            check_split_hbts(block, self.meta, self.plan, manifest, 1)
        check()
        with self.assertRaisesRegex(ContractError, "parent net"):
            check(dict(self.manifest, terminal_owners={"9": 8}))
        forged = copy.deepcopy(self.manifest)
        forged["hbt_ports"]["9"]["position"][0] += 1
        with self.assertRaisesRegex(ContractError, "manifest"):
            check(forged)
        for target, value, reason in [
                (block.getBTerms, [], "Missing"),
                (block.getBTerms, [term, named("__F3DGR_HBT_2")], "unexpected"),
                (term.getIoType, "OUTPUT", "connectivity"),
                (term.getNet, named("wrong"), "connectivity"),
                (term.getBPins, [pin, pin], "unfixed"),
                (pin.getPlacementStatus, "PLACED", "unfixed"),
                (pin.getBoxes, [box("M6_m", [2061, 2131, 1472, 1504])], "geometry"),
                (pin.getBoxes, [box("M6_m", [2068, 2122, 1472, 1504])], "geometry")]:
            with self.subTest(reason=reason):
                original, target.return_value = target.return_value, value
                with self.assertRaisesRegex(ContractError, reason):
                    check()
                target.return_value = original

    def test_split_ndr_original_pin_and_two_port_bridge(self):
        net = named("n")
        net.getSigType.return_value = "CLOCK"
        net.getNonDefaultRule.return_value = named("wide")
        net.isSpecial.return_value = False
        net.getITerms.return_value = []
        net.getBTerms.return_value = [named("clk"), named("__F3DGR_HBT_9")]
        sub = self.plan["parents"][0]["subnets"][0]
        args = (net, sub, {"sig_type": "CLOCK", "ndr": "wide"},
                {"0:0": {"kind": "bterm", "name": "clk", "die": 0}}, self.ports)
        check_stack_subnet(*args, split=True)
        net.getNonDefaultRule.return_value = None
        with self.assertRaisesRegex(ContractError, "NDR"):
            check_stack_subnet(*args, split=True)
        net.getNonDefaultRule.return_value = named("wide")
        net.getBTerms.return_value = [named("__F3DGR_HBT_8"), named("__F3DGR_HBT_9")]
        with self.assertRaisesRegex(ContractError, "connectivity"):
            check_stack_subnet(*args, split=True)
        sub["pins"][0] = [8, -1]
        self.ports["8"] = {"name": "__F3DGR_HBT_8"}
        check_stack_subnet(*args, split=True)

    def mixed_site_fixture(self):
        tech, block = self.tech, Mock()
        block.getDieArea.return_value = box("die", [0, 8000, 0, 8000])
        block.getDbUnitsPerMicron.return_value = 1000
        block.findTrackGrid.return_value.getGridX.return_value = [95, 2095, 4095, 6095]
        block.findTrackGrid.return_value.getGridY.return_value = list(range(16, 8000, 64))
        hbt, access = Mock(), Mock()
        hbt.getBoxes.return_value = [box(layer, coords) for layer, coords in self.meta["via_boxes"]]
        access.getBottomLayer.return_value = self.layers["M6_m"]
        access.getBoxes.return_value = [box("V5_m", [-16, 16, -16, 16])]
        tech.findVia.side_effect = {"hb_layer_0": hbt, "VIA56_m": access}.get
        self.layers["hb_layer"].getTechLayerCutSpacingTableDefRules.return_value = []
        return block, tech

    def test_symmetric_one_micron_cut_uses_real_tracks_and_staggered_m10_pads(self):
        block, tech = self.mixed_site_fixture()
        sites, _, _ = make_sites(block, tech, self.profile, [])
        self.assertEqual(sorted({s["x"] for s in sites}), [2095, 4095, 6095])
        self.assertEqual(sorted({s["y"] for s in sites}), list(range(464, 7600, 1024)))
        for x in (2095, 4095, 6095):
            allowed = [s["y"] for s in sites if s["x"] == x and not s["blocked"]]
            self.assertTrue(all(b-a >= 1600 for a, b in zip(allowed, allowed[1:])))
        self.layers["hb_layer"].getSpacing.return_value = 1568
        with self.assertRaisesRegex(ContractError, "968 nm"):
            make_sites(block, tech, self.profile, [])

    def test_mixed_sites_do_not_reserve_the_nearest_m9_tracks(self):
        block, tech = self.mixed_site_fixture()
        self.assertNotIn("split_access_via", self.profile)
        sites, _, _ = make_sites(block, tech, self.profile, [])
        column = {s["y"]: s for s in sites if s["x"] == 2095}
        # The nearest M9 tracks are 3270 and 4870 nm. Both pads fit, so
        # leave the choice of actual via9 positions to detailed routing.
        self.assertFalse(column[2512]["blocked"])
        self.assertFalse(column[4560]["blocked"])
        self.assertEqual(column[3536]["blocked_by"], "M10_landing")

    def test_direct_xy_keeps_grid_and_applies_m10_pad_mask(self):
        block, tech = self.mixed_site_fixture()
        table = Mock()
        table.isVertical.return_value = True
        table.isHorizontal.return_value = False
        table.getExactAlignedSpacing.return_value = 968
        table.getDefault.return_value = table.getSpacing.return_value = 1568
        self.layers["hb_layer"].getTechLayerCutSpacingTableDefRules.return_value = [table]
        self.profile["direct_hbt_xy"] = True
        sites, _, _ = make_sites(block, tech, self.profile, [])
        self.assertEqual(sorted({s["x"] for s in sites}), [2095, 4095, 6095])
        column = [s for s in sites if s["x"] == 2095]
        self.assertEqual([s["y"] for s in column[:3]], [464, 1488, 2512])
        self.assertEqual([s["blocked"] for s in column[:3]], [False, True, False])


if __name__ == "__main__":
    unittest.main()
