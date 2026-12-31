"""Contract at the Pin3D / timing3d boundary, without OpenROAD."""
import contextlib
from io import StringIO
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts_3droute"))
from contract import ContractError
from f3dgr import read_routes
from f3dgr_bonding import make_plan
from f3dgr_joint import check_final_rc, commit_moves, joint_env, lattice, layout, local_anchors, pin_info
from run_f3dgr import arguments


class LocalAccessContract(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.log = Path(tmp.name) / "joint.log"
        self.proof = Path(tmp.name) / "joint.out.local"
        self.routes = Path(tmp.name) / "joint.routes"
        self.routes.write_text("PIN3D_ROUTES_V1 1\nn0 0\n")
        self.sub = dict(name="internal", die=0)
        self.pins = [[(0,0,0), (0,1,0)], [(1,1,0), (0,1,0), (0,0,0)]]

    def read(self, anchors):
        return read_routes(self.routes, [0,1], [[0,100,200],[0,120]],
                           {"n0":(self.sub,self.pins)}, local_anchors=anchors)

    def test_physical_local_via_preserves_selected_cell_and_layers(self):
        # SweRV net7937 and net13796 reduced to two cells. Both have an
        # M1/M2 edge in cell 1. Only the second could also use M1 in cell 0.
        self.log.write_text("")
        anchors = local_anchors(self.proof, self.log)
        self.assertEqual(anchors, {})
        self.routes.write_text("PIN3D_ROUTES_V1 1\nn0 1\n0 1 0 1 1 0\n")
        m1, m2 = (0,1,0), (1,1,0)
        for pins in ([[m1], [m2, (0,0,0)]],
                     [[m1, (0,0,0)], [m2, (0,0,0)]],
                     [[m2], [m1], [m1]],
                     [[m1], [m2], [m1], [m2]]):
            with self.subTest(pins=pins):
                self.pins = pins
                result = self.read(anchors)
                self.assertEqual(result["segments"], 1)
                self.assertEqual(self.sub["guides"], [
                    dict(layer=l, bounds=[100,200,0,120]) for l in (0,1)])

    def test_local_via_must_reach_every_terminal(self):
        self.pins = [[(0,1,0)], [(1,1,0)], [(0,0,0)]]
        self.routes.write_text("PIN3D_ROUTES_V1 1\nn0 1\n0 1 0 1 1 0\n")
        with self.assertRaisesRegex(ContractError, "reach every pin"):
            self.read({})
        self.routes.write_text("PIN3D_ROUTES_V1 1\nn0 0\n")
        with self.assertRaisesRegex(ContractError, "Unrouted nonlocal"):
            self.read({})

    def test_same_layer_point_preserves_selected_cell_and_layer(self):
        self.proof = self.proof.with_suffix(".points")
        prefix = "PIN3D_LOCAL_POINTS count="
        self.log.write_text(prefix + "1\n")
        self.proof.write_text("n0 1 1 0\n")
        points = local_anchors(self.proof, self.log, prefix)
        sub = dict(name="same", die=0, pins=[[i,0] for i in range(3)])
        aps = [[(0,0,0), (1,1,0)] for _ in sub["pins"]]
        def read(records):
            return read_routes(self.routes, [0,1], [[0,100,200],[0,120]],
                               {"n0":(sub,aps)}, local_points=records)
        self.assertEqual(read(points)["same_layer_points"], 1)
        self.assertEqual(sub["local_point"], [1,1,0])
        self.assertEqual(sub["guides"], [dict(layer=1, bounds=[100,200,0,120])])
        with self.assertRaisesRegex(ContractError, "Missing same-layer"):
            read({})
        with self.assertRaisesRegex(ContractError, "Invalid same-layer"):
            read({"n0":(0,1,0)})
        sub["pins"][1][1] = -1
        with self.assertRaisesRegex(ContractError, "Invalid same-layer"):
            read(points)
        self.proof.write_text("")
        with self.assertRaisesRegex(ContractError, "Incomplete joint"):
            local_anchors(self.proof, self.log, prefix)

    def test_common_access_preserves_selected_cell(self):
        self.log.write_text("PIN3D_LOCAL_ACCESS common_m1=1\n")
        self.proof.write_text("n0 0 1 0\n")
        anchors = local_anchors(self.proof, self.log)
        for pins in (self.pins, self.pins[::-1]):
            self.pins = pins
            result = self.read(anchors)
            self.assertEqual((result["local_stacks"],result["segments"]), (1,0))
            self.assertEqual(self.sub["guides"], [
                dict(layer=l, bounds=[100,200,0,120]) for l in (0,1)])

    def test_missing_duplicate_or_inconsistent_access_records(self):
        self.log.write_text("old driver\n")
        self.assertEqual(local_anchors(self.proof, self.log), {})
        self.log.write_text("PIN3D_LOCAL_ACCESS common_m1=1\n")
        for body in (None,"","n0 0 1 0\nn0 0 1 0\n","n0 0 1 0\nn1 0 0 0\n"):
            if body is not None:
                self.proof.write_text(body)
            with self.subTest(body=body), self.assertRaises(ContractError):
                local_anchors(self.proof, self.log)

    def test_anchor_cannot_override_geometry_or_real_route(self):
        for anchor in ({"n0":(1,1,0)}, {"n0":(0,2,0)}, {"n1":(0,1,0)}):
            with self.subTest(anchor=anchor), self.assertRaises(ContractError):
                self.read(anchor)
        self.pins[1].remove((0,1,0))
        with self.assertRaisesRegex(ContractError,"Invalid local"):
            self.read({"n0":(0,1,0)})
        self.routes.write_text("PIN3D_ROUTES_V1 1\nn0 1\n0 1 0 1 1 0\n")
        with self.assertRaisesRegex(ContractError,"Unmatched"):
            self.read({"n0":(0,1,0)})


class JointContract(unittest.TestCase):
    def setUp(self):
        m = self.merged = dict(
            dbu=1000, die_region=[0, 8000, 0, 8000], boundary=3,
            terminal_shape_template=[-10, 10, -12, 12],
            layers=[{}, {}, dict(name="M3", direction=1, track_coordinates=[100, 3300]),
                    {}, dict(name="M3_m", direction=0, track_coordinates=[200, 1928]), {}, {}],
            macros=[], instances=[], nets=[])
        self.meta = dict(sites=[], pins={}, profile=dict(
            drt_gcell_pitch_um=2.85, top_drt_gcell_pitch_um=1.08))
        for i, (x, y) in enumerate(((100, 200), (3300, 200), (100, 1928), (3300, 1928))):
            self.meta["sites"].append(dict(id=i, x=x, y=y, blocked=i == 3))
        for i, x in enumerate((100, 3300)):
            pins = []
            for die, l in enumerate((0, 6)):
                j = len(m["instances"])
                m["instances"].append({"macro": j})
                m["macros"].append({"pins": [[dict(layer=l, bounds=[x, x+1, 200, 210])]]})
                self.meta["pins"][f"{j}:0"] = dict(die=die, kind="iterm", inst=f"u{j}",
                                                   pin="Z" if not die else "A", driver=not die)
                pins.append([j, 0])
            m["nets"].append(dict(index=i, name=f"net_{i}", pins=pins, terminal_removed=True))
        self.plan, self.physical = make_plan(m, self.meta["sites"])

    def move(self, text):
        return commit_moves(StringIO("PIN3D_JOINT_ROUTES_V1 " + text), self.merged,
                            self.meta, self.plan, self.physical)

    def test_rectangular_mask_is_distinct_from_gr_pitch(self):
        self.assertEqual(lattice(self.meta["sites"]), (100, 200, 3200, 1728, 2, 2))
        with self.assertRaises(ContractError):
            lattice(self.meta["sites"][:-1])
        tile, edges, layers, bottom = layout(self.merged, self.meta["profile"])
        self.assertEqual((tile, bottom, layers), (1080, 3, [0, 1, 2, 4, 5]))
        self.assertEqual(edges[0][-2:], [7560, 8000])
        self.assertEqual(layout(self.merged, dict(self.meta["profile"],
            bottom_access_stack=["via8", "via9"]))[2], [0, 4, 5])

    def test_both_ends_see_moved_site_and_top_pin_is_projected(self):
        callbacks, changes = self.move("1 2\nT0 100 200 100 1928\n")
        self.assertEqual((callbacks, len(changes)), (2, 1))
        self.assertEqual(self.plan["terminals"][0]["site_id"], 2)
        self.assertEqual(self.physical["terminals"][0]["port"]["bounds"], [90, 110, 1916, 1940])
        _, edges, layers, bottom = layout(self.merged, self.meta["profile"])
        for die, sub in enumerate(self.plan["parents"][0]["subnets"]):
            actual = list(pin_info(self.merged, self.meta, sub, self.plan["terminals"],
                                   layers, edges, bottom))
            self.assertEqual(actual[1][-1], [(2+die, 0, 1)])
            self.assertEqual(actual[0][-1], [(4 if die else 0, 0, 0)])

    def test_atomic_swap_is_valid(self):
        self.move("2 1\nT0 100 200 3300 200\nT1 3300 200 100 200\n")
        self.assertEqual([t["site_id"] for t in self.plan["terminals"]], [1, 0])

    def test_incomplete_or_illegal_proposals_are_not_published(self):
        for text in ("0 0", "1 2\nT0 100 200 3300 1928", "1 1\nT0 100 200 999 999",
                     "1 1\nT0 100 201 100 1928", "1 2\nT0 100 200 3300 200",
                     "2 1\nT1 3300 200 100 1928\nT1 3300 200 100 1928"):
            with self.subTest(text=text), self.assertRaises(ValueError):
                plan, physical = make_plan(self.merged, self.meta["sites"])
                commit_moves(StringIO("PIN3D_JOINT_ROUTES_V1 "+text), self.merged,
                             self.meta, plan, physical)

    def test_host_environment_cannot_override_sharing_or_inject_stale_repair(self):
        with mock.patch.dict(os.environ, {"MYGR_SHARE_L": "1", "MYGR_FLOW": "other",
                                         "MYGR_PIN3D_NO_SHARING": "1",
                                         "PIN3D_JOINT_REPAIR_DIR": "bad"}, clear=True):
            env = joint_env(Path("cts"), {"lefs": ["a b", "c"]}, Path("e"), "/lut", 4)
        self.assertEqual(env["MYGR_FLOW"], "timing3d")
        self.assertEqual(env["MYGR_PIN3D_NO_SHARING"], "0")
        self.assertEqual(env["MYGR_CONTEST_METAL_SHARING_CONTRACT"], "1")
        with mock.patch.dict(os.environ, {"F3DGR_METAL_SHARING": "0"}, clear=True):
            off = joint_env(Path("cts"), {"lefs": []}, Path("e"), "/lut", 4)
        self.assertEqual(off["MYGR_PIN3D_NO_SHARING"], "1")
        self.assertEqual(off["MYGR_CONTEST_METAL_SHARING_CONTRACT"], "0")
        self.assertEqual(env["MYGR_MOVE_INPUT_HBT"], "1")
        self.assertNotIn("MYGR_SHARE_L", env)
        self.assertNotIn("PIN3D_JOINT_REPAIR_DIR", env)

    def test_complete_last_refresh_is_required(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp) / "sta.log"
            full = "[pin3d-final-rc] physical=1 trees=605 failed=0 parents=579\n"
            covered = "PIN3D_JOINT_FINAL_RC parents=579 expected=579\n"
            for bad in (full, covered, covered+full, full+covered.replace("579", "578"),
                        full.replace("failed=0", "failed=1")+covered):
                log.write_text(bad)
                with self.assertRaises(ContractError):
                    check_final_rc(log, 605, 26)
            log.write_text(full + covered)
            self.assertEqual(check_final_rc(log, 605, 26), 579)

    def test_incremental_coverage_checks_the_retained_and_active_sets(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp) / "sta.log"
            reuse = mock.Mock(active_keys={"n1","n2"}, cells={(0,0),(1,0)})
            reuse.delta.active = {"cross"}
            retained = "PIN3D_JOINT_RETAINED boxes=3 portals=2\n"
            physical = "[pin3d-final-rc] physical=1 trees=2 failed=0 parents=1\n"
            replay = "PIN3D_JOINT_RC_REPLAY retained=3 active=1 total=4\n"
            final = "PIN3D_JOINT_FINAL_RC parents=4 expected=4\n"
            valid = retained + physical + replay + final
            log.write_text(valid)
            self.assertEqual(check_final_rc(log, 5, 1, reuse), 4)
            for bad in (physical + replay + final, valid.replace("portals=2","portals=0"),
                        valid.replace("retained=3","retained=2"), valid + replay,
                        valid.replace(physical,""), valid + final):
                log.write_text(bad)
                with self.assertRaises(ContractError):
                    check_final_rc(log, 5, 1, reuse)
            reuse.active_keys = reuse.delta.active = set()
            log.write_text(retained.replace("boxes=3","boxes=5") +
                           "PIN3D_JOINT_RC_REPLAY retained=4 active=0 total=4\n" + final)
            self.assertEqual(check_final_rc(log, 5, 1, reuse), 4)

    def test_no_implicit_fallback_for_invalid_mode_or_repair(self):
        flags = ["--input", "a", "--output", "b", "--platform", "p",
                 "--flute-dir", "f"]
        for values in ({"F3DGR_MODE": "joint", "F3DGR_INCREMENTAL": "1", "F3DGR_REPAIR": "0"},
                       {"F3DGR_MODE": "typo"}, {"F3DGR_MODE": "fixed", "F3DGR_REPAIR": "1"},
                       {"F3DGR_MODE": "joint", "F3DGR_REPAIR": "-1"}):
            with mock.patch.dict(os.environ, values, clear=True), \
                    contextlib.redirect_stderr(StringIO()), self.assertRaises(SystemExit):
                arguments(flags)


if __name__ == "__main__":
    unittest.main()
