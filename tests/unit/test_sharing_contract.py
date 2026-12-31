"""Metal sharing at the handoff from joint GR to fixed-HBT DRT."""
from pathlib import Path
import sys
import unittest
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts_3droute"))
from assemble import check_stack_subnet, landing_endpoint
from contract import ContractError, validate_plan
from stack_input import stack_instances, stack_net_name


def excursion(home=0):
    metadata = {
        "pins": {f"{i}:0": {"die": home} for i in (0, 1)},
        "sites": [{"id": i, "x": 1200 + 3200*i, "y": 2000} for i in (0, 1)],
        "profile": {"bottom_layers": ["M1", "M8", "M9", "M10"],
                    "top_layers": ["M6_m", "M2_m", "M1_m"],
                    "bottom_access_stack": ["via8_0", "via9_0"]},
        "via_boxes": [["M8", [-200, 200, -200, 200]], ["M6_m", [-27, 27, -16, 16]]],
    }
    merged = {"nets": [{"index": 0, "name": "n", "terminal_removed": False,
                        "pins": [[0, 0], [1, 0]]}]}
    subnets = [{"name": "left", "die": home, "pins": [[0, 0], [0, -1]]},
               {"name": "bridge", "die": 1-home, "pins": [[0, -1], [1, -1]]},
               {"name": "right", "die": home, "pins": [[1, -1], [1, 0]]}]
    plan = {"engine": "f3dgr", "metal_sharing": True,
            "parents": [{"index": 0, "name": "n", "cross_die": False, "subnets": subnets}],
            "terminals": [{"id": s["id"], "site_id": s["id"], "position": [s["x"], s["y"]]}
                          for s in metadata["sites"]]}
    return metadata, merged, plan, {"terminals": [{"index": i} for i in (0, 1)]}


class SharingContractTests(unittest.TestCase):
    def test_both_directions_use_one_fixed_bridge_on_the_correct_layer(self):
        for home in (0, 1):
            with self.subTest(home=home):
                args = excursion(home)
                meta, _, plan, _ = args
                left, bridge, right = plan["parents"][0]["subnets"]
                plan["parents"][0]["subnets"] = [right, left, bridge]
                self.assertEqual(validate_plan(*args), {0: 0, 1: 0})
                hbts = stack_instances(meta, plan)
                side, far = ("BOT", "TOP")[home], ("TOP", "BOT")[home]
                for key, subnet in (("0", left), ("1", right)):
                    pins = hbts[key]["pins"]
                    self.assertEqual(pins[side]["net"], stack_net_name(subnet))
                    self.assertEqual(pins[far]["net"], stack_net_name(bridge))
                    self.assertEqual((pins["BOT"]["layer"], pins["TOP"]["layer"]), ("M8", "M6_m"))

    def test_top_only_net_can_escape_both_ends_of_the_bottom_landing(self):
        meta, _, plan, _ = excursion(1)
        hbts = stack_instances(meta, plan)
        pads = [(h["position"], h["pins"]["BOT"]["boxes"][0]) for h in hbts.values()]
        a, b = (1400, 2000, 0), (4200, 2000, 0)
        self.assertEqual(landing_endpoint(a, b, 400, pads), (1200, 2000, 0))
        self.assertEqual(landing_endpoint(b, a, 400, pads), (4400, 2000, 0))

    def test_reloaded_bridge_must_connect_the_planned_pins_only(self):
        meta, _, plan, _ = excursion(1)
        hbts = stack_instances(meta, plan)
        bridge = plan["parents"][0]["subnets"][1]
        net = Mock()
        net.getBTerms.return_value = []
        net.getSigType.return_value = "SIGNAL"
        net.isSpecial.return_value = False
        net.getNonDefaultRule.return_value = None
        pins = []
        for h in hbts.values():
            pin = Mock()
            pin.getInst.return_value.getName.return_value = h["name"]
            pin.getMTerm.return_value.getName.return_value = "BOT"
            pins.append(pin)
        net.getITerms.return_value = pins
        args = (net, bridge, {"sig_type": "SIGNAL"}, meta["pins"], hbts)
        check_stack_subnet(*args)
        pins[0].getMTerm.return_value.getName.return_value = "TOP"
        with self.assertRaisesRegex(ContractError, "connectivity"):
            check_stack_subnet(*args)

    def test_sharing_requires_explicit_joint_plan_policy(self):
        for change in ({"engine": "other"}, {"metal_sharing": False}, {"metal_sharing": "1"}):
            args = excursion()
            args[2].update(change)
            with self.subTest(change=change), self.assertRaisesRegex(ContractError, "metal sharing"):
                validate_plan(*args)

    def test_duplicate_or_missing_hbt_pin_and_same_site_are_rejected(self):
        for case in ("duplicate", "missing", "collision", "blocked", "moved", "wrong_parent"):
            args = excursion()
            meta, _, plan, _ = args
            parent = plan["parents"][0]
            bridge = parent["subnets"][1]["pins"]
            if case == "duplicate":
                bridge.append([0, -1])
            elif case == "missing":
                bridge.pop()
            elif case == "collision":
                plan["terminals"][1].update(site_id=0, position=[1200, 2000])
            elif case == "blocked":
                meta["sites"][0]["blocked"] = True
            elif case == "moved":
                plan["terminals"][0]["position"][0] += 1
            else:
                parent["cross_die"] = True
            with self.subTest(case=case), self.assertRaises(ContractError):
                validate_plan(*args)

    def test_parallel_hbts_cannot_hide_an_isolated_original_pin(self):
        args = excursion()
        left, bridge, right = args[2]["parents"][0]["subnets"]
        left["pins"].append(right["pins"].pop(0))
        with self.assertRaisesRegex(ContractError, "topology"):
            validate_plan(*args)

    def test_no_empty_excursion_or_lost_logical_terminal(self):
        args = excursion()
        left, bridge, right = args[2]["parents"][0]["subnets"]
        right["pins"].pop()
        with self.assertRaisesRegex(ContractError, "lost or duplicated"):
            validate_plan(*args)
        left["pins"].append([1, 0])
        with self.assertRaisesRegex(ContractError, "topology"):
            validate_plan(*args)

    def test_mixed_parent_cannot_request_extra_hbt(self):
        meta, merged, plan, _ = args = excursion()
        meta["pins"]["2:0"] = {"die": 1}
        merged["nets"][0]["terminal_removed"] = True
        merged["nets"][0]["pins"].append([2, 0])
        parent = plan["parents"][0]
        parent["cross_die"] = True
        parent["subnets"][1]["pins"].append([2, 0])
        with self.assertRaisesRegex(ContractError, "Extra HBT"):
            validate_plan(*args)


if __name__ == "__main__":
    unittest.main()
