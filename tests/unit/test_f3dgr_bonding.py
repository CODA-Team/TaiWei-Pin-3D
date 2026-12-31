"""Independent fixed HBT planning for the F3DGR adapter."""

import copy
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts_3droute"))
from contract import ContractError, validate_plan
from f3dgr_bonding import make_plan


class BondingTests(unittest.TestCase):
    def setUp(self):
        self.merged = {
            "dbu": 1000, "die_region": [0, 1000, 0, 1000], "boundary": 2,
            "layers": [
                {"name": "M1"},
                {"name": "M2", "direction": 1, "track_coordinates": [100, 300, 650]},
                {"name": "__F3DGR_INTERFACE__"},
                {"name": "M1_m", "direction": 0, "first_track": 100,
                 "pitch": 100, "last_track": 900},
            ],
            "terminal_shape_template": [-16, 16, -16, 16],
            "macros": [], "instances": [], "nets": [],
        }
        self.metadata = {"pins": {}, "sites": [
            {"id": 0, "x": 100, "y": 100},
            {"id": 1, "x": 300, "y": 200, "blocked": True},
            {"id": 2, "x": 650, "y": 200},
            {"id": 3, "x": 300, "y": 300},
        ]}

    def add_net(self, *points):
        net_id = len(self.merged["nets"])
        pins = []
        for layer, x, y in points:
            idx = len(self.merged["instances"])
            shape = {"layer": layer, "bounds": [x - 1, x + 1, y - 1, y + 1]}
            self.merged["macros"].append({"pins": [[shape]]})
            self.merged["instances"].append({"macro": idx})
            self.metadata["pins"][f"{idx}:0"] = {"die": int(layer > self.merged["boundary"])}
            pins.append([idx, 0])
        mixed = len({layer > self.merged["boundary"] for layer, x, y in points}) > 1
        self.merged["nets"].append({"index": net_id, "name": f"net{net_id}",
                                    "pins": pins, "terminal_removed": mixed})

    def plan(self):
        result = make_plan(self.merged, {"sites": self.metadata["sites"]})
        validate_plan(self.metadata, self.merged, *result)
        return result

    def test_mixed_uses_one_pair_and_local_nets_never_borrow(self):
        self.add_net((0, 200, 200), (3, 330, 200), (1, 305, 200))
        self.add_net((0, 100, 100), (1, 800, 800))
        self.add_net((3, 200, 600), (3, 800, 700))
        original = copy.deepcopy(self.merged)
        plan, planned = self.plan()
        self.assertEqual(original, self.merged)
        self.assertEqual(planned["subnet_dies"], [[0, 1], [0], [1]])
        self.assertEqual(len(plan["terminals"]), 1)
        self.assertEqual(plan["terminals"][0]["position"], [300, 300])
        self.assertEqual(planned["terminals"][0]["port"],
                         {"layer": 2, "bounds": [284, 316, 284, 316]})
        self.assertEqual(planned["subnet_pins"][0],
                         [[[0, 0], [2, 0], [0, -1]], [[1, 0], [0, -1]]])
        self.assertFalse(plan["routing_performed"])
        self.assertTrue(all(not s["guides"] for n in plan["parents"] for s in n["subnets"]))

    def test_deterministic_sites_prioritize_tight_net(self):
        self.add_net((0, 90, 100), (3, 500, 500))
        self.add_net((0, 280, 300), (3, 320, 300))
        first, planned = self.plan()
        self.assertEqual([s["site_id"] for s in first["terminals"]], [0, 3])
        self.metadata["sites"].reverse()
        self.assertEqual((first, planned), self.plan())

    def test_insufficient_sites_never_reuse_or_unblock(self):
        for _ in range(4):
            self.add_net((0, 100, 100), (3, 300, 300))
        with self.assertRaisesRegex(ContractError, "4 mixed nets, 3 legal sites"):
            self.plan()

    def test_catalog_rejects_duplicate_coordinates_and_off_track_sites(self):
        self.add_net((0, 100, 100), (3, 300, 300))
        self.metadata["sites"].append({"id": 4, "x": 100, "y": 100})
        with self.assertRaisesRegex(ContractError, "Duplicate HBT"):
            self.plan()
        self.metadata["sites"][-1]["x"] = 500
        with self.assertRaisesRegex(ContractError, "off track"):
            self.plan()

    def test_no_crossing_needs_no_sites(self):
        self.add_net((0, 100, 100), (1, 200, 200))
        self.metadata["sites"] = []
        self.assertEqual(self.plan()[0]["terminals"], [])

    def test_mixed_classification_is_checked_before_routing(self):
        self.add_net((0, 100, 100), (3, 200, 200))
        self.merged["nets"][0]["terminal_removed"] = False
        with self.assertRaisesRegex(ContractError, "cross-die flag"):
            self.plan()


if __name__ == "__main__":
    unittest.main()
