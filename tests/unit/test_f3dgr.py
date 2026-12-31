"""Independent F3DGR GCell exchange, mapping and failure checks."""
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts_3droute"))
from contract import ContractError, validate_grt_source
from f3dgr import access_points, capacities, grids, layer_map, read_routes


class F3DGRTests(unittest.TestCase):
    def setUp(self):
        self.merged = dict(boundary=10, layers=[{}] * 17, die_region=[0, 3700, 0, 3900], dbu=1000)
        self.profile = dict(bottom_access_stack=["via8_0", "via9_0"],
                            drt_gcell_pitch_um=2.85, top_drt_gcell_pitch_um=1.1)
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.routes = Path(tmp.name) / "output"
        self.edges = [[0, 100, 200, 275], [0, 100, 200]]

    def test_mirrored_top_and_bottom_stack_have_independent_grids(self):
        maps = [layer_map(self.merged, self.profile, d) for d in (0,1)]
        self.assertEqual(maps, [list(range(8)), [16,15,14,13,12,11]])
        expected = [[(7,0,1)], [(5,2,2)]]
        for d in (0,1):
            grid = grids(self.merged, self.profile, d)
            self.assertEqual(access_points(self.merged, maps[d], grid,
                                           {4: {"position": [2400,2850]}}, [4,-1]), expected[d])

    def test_real_track_capacity_and_overlapping_obstacles(self):
        l = dict(direction=0, track_coordinates=[10,30,60,140,175], default_spacing=5, width=10)
        self.assertEqual(list(capacities(l,self.edges,[])), [3,2,3,2,0,0])
        obs = [[80,85,0,20], [80,85,0,20]]
        # A track at 30 has exactly the required clearance.
        self.assertEqual(list(capacities(l,self.edges,obs)), [2,2,3,2,0,0])
        l.update(direction=1, track_coordinates=[10,30,60,140,175,230])
        self.assertEqual(list(capacities(l,self.edges,[[220,240,70,90]])), [3,0,2,0,0,0])

    def read(self, text, pins):
        self.routes.write_text("PIN3D_ROUTES_V1 1\nn0 " + text)
        sub = {"name": "a[3]"}
        read_routes(self.routes, [16,15,14], self.edges, {"n0": (sub, pins)})
        return sub["guides"]

    def test_via_guide_spans_all_layers_and_clips_last_cell(self):
        guides = self.read("1\n0 2 1 2 2 1\n", [[(0,2,1)],[(2,2,1)]])
        self.assertEqual([g["layer"] for g in guides], [16,15,14])
        self.assertEqual(guides[0]["bounds"], [200,275,100,200])

    def test_two_disconnected_segments_cannot_cover_a_net(self):
        with self.assertRaisesRegex(ContractError, "Disconnected"):
            self.read("2\n1 0 0 1 1 0\n1 0 1 1 1 1\n", [[(1,0,0)], [(1,1,1)]])

    def test_connected_tree_must_reach_all_pins(self):
        with self.assertRaisesRegex(ContractError, "reach every pin"):
            self.read("1\n1 0 0 1 1 0\n", [[(1,0,0)], [(1,2,0)]])

    def test_top_override_keeps_bottom_and_requires_integer_dbu(self):
        original = grids(self.merged, self.profile, 0)
        self.profile["top_drt_gcell_pitch_um"] = "1.08"
        self.assertEqual(grids(self.merged, self.profile, 0), original)
        self.assertEqual(grids(self.merged, self.profile, 1)[0][1], 1080)
        self.profile["top_drt_gcell_pitch_um"] = "1.0805"
        with self.assertRaisesRegex(ContractError, "integer"):
            grids(self.merged, self.profile, 1)

    def test_local_guide_and_invalid_result(self):
        self.assertEqual(len(self.read("0\n", [[(0,0,1)],[(0,0,1)]])), 2)
        for text in ["0\n","1\n0 0 1 1 1 0\n","1\n3 0 1 3 1 1\n","1\n0 0 0 0 3 0\n"]:
            with self.assertRaises(ContractError):
                self.read(text, [[(0,0,1)],[(0,1,1)]])

    def test_no_other_backend_can_claim_f3dgr_output(self):
        plan = dict(operation="route", routing_performed=True, engine="f3dgr",
                    parents=[dict(subnets=[dict(guides=[{}])])])
        validate_grt_source(plan, "f3dgr")
        with self.assertRaises(ContractError):
            validate_grt_source(plan, "other")
        with self.assertRaises(ContractError):
            validate_grt_source({**plan, "engine": "other"}, "f3dgr")
        with self.assertRaises(ContractError):
            validate_grt_source({**plan, "routing_performed": False}, "f3dgr")
        plan["parents"][0]["subnets"][0].clear()
        with self.assertRaises(ContractError):
            validate_grt_source(plan, "f3dgr")
