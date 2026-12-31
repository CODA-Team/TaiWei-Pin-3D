"""Boundary between the timing3d solution and the physical routing plan."""
from io import StringIO
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts_3droute"))
from contract import ContractError, validate_plan
from f3dgr_bonding import make_plan
from f3dgr_sharing import available_portals, commit_sharing


class BorrowedRoute(unittest.TestCase):
    def setup_plan(self, home=0):
        # One required bond and one mask. Two sites per GR cell.
        self.edges = [[10, 110, 210, 300], [20, 120, 220]]
        self.meta = dict(sites=[dict(id=i, x=x, y=40, blocked=i == 2)
                                for i,x in enumerate((20, 70, 120, 170, 220, 270))], pins={})
        self.merged = dict(boundary=2, dbu=1000, terminal_shape_template=[-5,5,-6,6],
                           instances=[], macros=[], nets=[], die_region=[10,300,20,220],
                           layers=[{},dict(name="M3", direction=1, track_coordinates=[s["x"] for s in self.meta["sites"]]),
                                   {},dict(name="M3_m", direction=0, track_coordinates=[40]),{}])
        for n, dies in enumerate(((0, 1), (home, home, home))):
            pins = []
            for k, die in enumerate(dies):
                i = len(self.merged["instances"])
                pins.append([i,0])
                self.merged["instances"].append(dict(macro=i))
                self.merged["macros"].append(dict(pins=[[dict(layer=4*die, bounds=[20,21,40,41])]]))
                self.meta["pins"][f"{i}:0"] = dict(driver=k == 0, die=die)
            self.merged["nets"].append(dict(index=n, name=("__PIN3D_SHARE_1_0","bus")[n],
                                            terminal_removed=not n, pins=pins))
        self.plan, self.design = make_plan(self.merged, self.meta["sites"])
        self.nets = {"n"+str(s["route_index"]): s for p in self.plan["parents"] for s in p["subnets"]}

    def commit(self, text):
        return commit_sharing(StringIO(text), self.merged, self.meta, self.plan, self.design,
                              self.nets, self.edges)

    def test_both_directions_preserve_pin_partition_and_unique_real_sites(self):
        for home in (0,1):
            self.setup_plan(home)
            self.assertEqual([s["id"] for s in available_portals(
                self.meta, self.plan, self.edges).values()], [1,3,4])
            info = self.commit("PIN3D_SHARING_V1 1\nn2 0 0 1 0\n2 2 0\n1 1\n")
            self.assertEqual(info[0]["terminals"], [1,2])
            self.assertEqual([t["site_id"] for t in self.plan["terminals"]], [0,1,3])
            self.assertEqual(self.design["subnet_dies"][1], [home,1-home,home])
            self.assertEqual(self.nets["n2_1"]["pins"], [[1,-1],[2,-1]])
            self.assertEqual(self.nets["n2_2"]["pins"], [[3,0],[2,-1]])
            self.assertEqual(self.design["terminals"][2]["port"]["bounds"], [165,175,34,46])
            self.assertEqual(validate_plan(self.meta, self.merged, self.plan, self.design), {0:0,1:1,2:1})
            self.assertFalse(self.plan["parents"][1]["cross_die"])
            self.assertEqual({s["route_index"] for s in self.nets.values()}, set(range(5)))

    def test_enabled_but_no_sharing_selected(self):
        self.setup_plan()
        self.assertEqual(self.commit("PIN3D_SHARING_V1 0\n"), [])
        self.assertEqual(len(self.nets), 3)
        self.assertTrue(self.plan["metal_sharing"])

    def test_no_implicit_fallback_or_illegal_sharing(self):
        for text in ("PIN3D_ROUTES_V1 3", "PIN3D_SHARING_V1 -1",
                     "PIN3D_SHARING_V1 1\nn0 0 0 1 0\n1 0\n1 1",
                     "PIN3D_SHARING_V1 1\nn2 0 0 0 0\n1 0\n2 1 2",
                     "PIN3D_SHARING_V1 1\nn2 0 0 5 1\n1 0\n2 1 2",
                     "PIN3D_SHARING_V1 1\nn2 0 0 1 0\n1 1\n2 0 2",
                     "PIN3D_SHARING_V1 1\nn2 0 0 1 0\n1 0\n2 1 1"):
            self.setup_plan()
            with self.subTest(text=text), self.assertRaises(ContractError):
                self.commit(text)


if __name__ == "__main__":
    unittest.main()
