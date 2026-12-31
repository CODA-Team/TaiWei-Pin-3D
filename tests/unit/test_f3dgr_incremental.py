"""Pure-Python ECO checkpoint checks. The C++ RC payload stays opaque here."""
from io import StringIO
from pathlib import Path
import json
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts_3droute"))
from contract import ContractError
from f3dgr import read_routes
from f3dgr_bonding import make_plan
from f3dgr_incremental import _Grid, overflow_neighbors, prepare, seal
from f3dgr_joint import commit_moves, layout, pin_info, write_joint
from joint_reuse import Reuse
from f3dgr_sharing import commit_sharing


class IncrementalCheckpoint(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.engine = self.root / "engine"
        self.engine.mkdir()
        self.meta = dict(profile=dict(drt_gcell_pitch_um=0.1), pins={}, instances={},
                         net_properties={}, sites=[dict(id=3*j+i, x=x, y=y, blocked=False)
                         for j,y in enumerate((40,140)) for i,x in enumerate((20,120,220))])
        layers = [dict(name=f"L{i}", direction=d, width=10, min_area=0,
                       default_spacing=5, track_coordinates=[20,120,220] if d else [40,140])
                  for i,d in enumerate((0,0,1,0,0,1,0))]
        self.m = dict(dbu=1000, boundary=3, obstacles=[], layers=layers,
                      die_region=[0,300,0,200], terminal_shape_template=[-4,4,-4,4],
                      macros=[], instances=[], nets=[])
        self.net("a", [(1,20,40),(4,20,40)])
        self.net("b", [(2,20,40),(2,120,40)])
        self.net("c", [(1,20,140),(1,120,140)])
        m = self.m
        plan, physical = make_plan(m,self.meta["sites"])
        commit_moves(StringIO("PIN3D_JOINT_ROUTES_V1 1 1\nT0 20 40 220 40\n"),
                     m, self.meta, plan, physical)
        keys = {"n"+str(s["route_index"]):s for p in plan["parents"] for s in p["subnets"]}
        info = commit_sharing(StringIO("PIN3D_SHARING_V1 1\nn2 0 0 1 0\n1 0\n1 1\n"),
                              m, self.meta, plan, physical, keys, layout(m,self.meta["profile"])[1])
        plan.update(engine="f3dgr",operation="route",routing_performed=True)
        for name,value in (("merged_design",m),("adapter",self.meta),
                           ("engine/route_plan",plan),("engine/hbt_sharing",info)):
            (self.root/(name+".json")).write_text(json.dumps(value))
        (self.engine/"joint.routes").write_text(
            "PIN3D_ROUTES_V1 6\nn0 2\n1 0 0 1 2 0\n1 2 0 2 2 0\n"
            "n1 1\n3 0 0 3 2 0\nn2_0 0\nn2_1 1\n3 0 0 3 1 0\nn2_2 0\nn3 1\n1 0 1 1 1 1\n")
        self.parse_routes(plan, keys, self.engine/"joint.routes")
        (self.engine/"route_plan.json").write_text(json.dumps(plan))
        (self.engine/"joint.problem").write_text("problem\n")
        (self.engine/"joint.out.local").write_text("")
        (self.engine/"joint.out.points").write_text("")
        (self.engine/"joint.rc").write_bytes(b"opaque RC test data")
        seal(self.root)

    def parse_routes(self, plan, keys, path):
        _, edges, layers, bottom = layout(self.m, self.meta["profile"])
        terms = {t["id"]:t for t in plan["terminals"]}
        data = {key:(s,[p[-1] for p in pin_info(self.m,self.meta,s,terms,layers,edges,bottom)])
                for key,s in keys.items()}
        return read_routes(path,layers,edges,data,[self.m["layers"][i]["direction"] for i in layers])

    def net(self, name, terminals):
        pins, dies = [], set()
        for index,(level,x,y) in enumerate(terminals):
            i = len(self.m["instances"])
            inst, die = f"U{i}", int(level > self.m["boundary"])
            dies.add(die)
            self.meta["instances"][inst] = dict(die=die,master="BUF")
            self.meta["pins"][f"{i}:0"] = dict(kind="iterm",inst=inst,
                        pin="A" if index else "Z",die=die,driver=not index)
            self.m["instances"].append(dict(name=inst, macro=i, position=[0,0]))
            self.m["macros"].append(dict(pins=[[dict(layer=level,bounds=[x,x+1,y,y+1])]]))
            pins.append([i,0])
        self.meta["net_properties"][name] = dict(sig_type="SIGNAL",ndr=None)
        self.m["nets"].append(dict(index=len(self.m["nets"]),name=name,pins=pins,
                                   terminal_removed=len(dies)>1))

    def delta(self, expand=()):
        self.plan, self.physical = make_plan(self.m,self.meta["sites"])
        return prepare(self.root,self.m,self.meta,self.plan,self.physical,expand=expand)

    def test_no_edit_uses_old_route_instead_of_planner_seed(self):
        d = self.delta()
        self.assertFalse(d.active)
        self.assertEqual(d.stats["retained"],3)
        self.assertEqual(d.reserved,[(20,40),(120,40)])
        self.assertEqual(self.plan["terminals"][0]["position"],[220,40])
        self.assertEqual(self.physical["terminals"][0]["port"]["bounds"],[216,224,36,44])
        self.assertEqual(d.demand,{(1,0,0):1,(1,1,0):1,(3,0,0):2,(3,1,0):1,(1,0,1):1})
        self.assertEqual(d.routes["n2_1"],[(3,0,0,3,1,0)])

    def test_parent_and_terminal_reindex_are_not_edits(self):
        self.m["nets"].reverse()
        for n,net in enumerate(self.m["nets"]):
            net["index"] = n
            net["pins"].reverse()
        self.m["instances"][2],self.m["instances"][3] = self.m["instances"][3],self.m["instances"][2]
        pins = self.meta["pins"]
        pins["2:0"],pins["3:0"] = pins["3:0"],pins["2:0"]
        d = self.delta()
        self.assertFalse(d.active)
        self.assertEqual(d.pin_map[(2,0)],(3,0))
        self.assertEqual(d.pin_map[(3,0)],(2,0))

    def test_same_layer_point_follows_parent_after_renumbering(self):
        self.m["nets"].reverse()
        for i, net in enumerate(self.m["nets"]):
            net["index"] = i
        delta = self.delta()
        old = next(p for p in delta.previous["parents"] if p["name"] == "c")
        old["subnets"][0]["local_point"] = [1,0,1]
        delta.routes["n3"] = []
        reuse = Reuse(delta, self.plan, 100, [0,0])
        self.assertEqual(reuse.frozen_points, {"n0":(1,0,1)})

    def test_no_op_replay_restores_both_ends_and_retained_borrow_after_renumbering(self):
        self.m["nets"].reverse()
        for i,n in enumerate(self.m["nets"]):
            n["index"] = i
            n["pins"].reverse()
        delta = self.delta()
        reuse = Reuse(delta,self.plan,100,[0,0])
        problem = self.root/"partial.problem"
        _,edges,_,nets = write_joint(problem,self.m,self.meta,self.plan,reuse)
        self.assertIn('H "R0"',problem.read_text())
        self.assertEqual(reuse.masks(self.meta["sites"]),([(20,40),(120,40),(220,40)],[]))
        partial = StringIO("PIN3D_SHARING_V1 0\nPIN3D_ROUTES_V1 0\n")
        records = commit_sharing(reuse.sharing_stream(partial),self.m,self.meta,self.plan,
                                 self.physical,nets,edges,retained=reuse.fixed_portals)
        self.assertEqual(records[0]["key"],"n1")
        combined = self.root/"combined.routes"
        with combined.open("x") as out:
            reuse.merge_routes(partial,out,nets)
        self.parse_routes(self.plan,nets,combined)
        reuse.verify(self.plan)
        self.plan["parents"][0]["subnets"][0]["guides"].clear()
        with self.assertRaisesRegex(ContractError,"Retained guides"):
            reuse.verify(self.plan)

    def test_changed_borrower_frees_both_sites_and_all_subnets(self):
        self.meta["instances"]["U3"]["master"] = "BUF2"
        d = self.delta()
        self.assertEqual(d.active,{"b"})
        self.assertEqual(d.reserved,[])
        self.assertEqual(d.demand[(3,0,0)],1)

    def test_only_active_bond_can_move_and_cannot_take_a_borrowed_site(self):
        # T0 is retained, T1 is new. The projected solver renumbers T1 to T0.
        self.net("new", [(1,20,140),(4,20,140)])
        delta = self.delta()
        reuse = Reuse(delta,self.plan,100,[0,0])
        self.assertEqual(reuse.movable, {"T0":"T1"})
        def move(key, x, y):
            raw = StringIO(f"PIN3D_JOINT_ROUTES_V1 1 1\n{key} 20 140 {x} {y}\n")
            return commit_moves(raw,self.m,self.meta,self.plan,self.physical,reuse)
        with self.assertRaisesRegex(ContractError, "retained HBT"):
            move("R0",120,140)
        with self.assertRaisesRegex(ContractError, "retained borrowing site"):
            move("T0",20,40)
        _, moves = move("T0",120,140)
        self.assertEqual(moves,[dict(name="T1",before=[20,140],after=[120,140])])
        self.assertEqual([t["position"] for t in self.physical["terminals"]],[[220,40],[120,140]])

    def test_pin_move_inside_cell_and_changed_ndr(self):
        self.m["macros"][0]["pins"][0][0]["bounds"] = [21,22,40,41]
        self.meta["net_properties"]["c"]["ndr"] = "clock"
        d = self.delta()
        self.assertEqual(d.active,{"a","c"})
        self.assertEqual(d.demand,{(3,0,0):1})
        self.assertEqual(self.plan["terminals"][0]["position"],[220,40])

    def test_new_obstruction_and_newly_blocked_bond(self):
        self.m["obstacles"].append(dict(layer=1,bounds=[60,70,39,41]))
        d = self.delta()
        self.assertEqual(d.active,{"a"})
        self.assertGreater(d.stats["reduced_edges"],0)
        self.m["obstacles"].clear()
        self.meta["sites"][2]["blocked"] = True
        d = self.delta()
        self.assertEqual(d.active,{"a"})
        self.assertNotIn(tuple(self.plan["terminals"][0]["position"]), d.reserved+[(220,40)])

    def test_disappearing_parent_and_new_crossing_do_not_steal_frozen_sites(self):
        self.m["nets"].pop()
        self.net("new",[(1,20,40),(4,20,40)])
        d = self.delta()
        self.assertEqual((d.stats["added"],d.stats["deleted"]),(1,1))
        self.assertNotIn((1,0,1),d.demand)
        self.assertEqual(d.active,{"new"})
        self.assertNotIn(tuple(self.plan["terminals"][1]["position"]), d.reserved+[(220,40)])

    def test_mandatory_priority_releases_the_entire_borrower(self):
        for site in self.meta["sites"][3:]:
            site["blocked"] = True
        self.net("new",[(1,20,40),(4,20,40)])
        d = self.delta()
        self.assertEqual(d.active,{"b","new"})
        self.assertFalse(d.reserved)

    def test_no_double_charge_per_wire_or_shared_via_landing(self):
        self.m["layers"][1]["min_area"] = 400
        self.m["layers"][2]["min_area"] = 400
        grid = _Grid(self.m,self.meta)
        q = dict(subnets=[dict(die=0)])
        lines = [(1,0,0,1,2,0),(1,1,0,1,0,0),(0,1,0,1,1,0),(1,1,0,2,1,0)]
        result = grid.resources(q,["a"],{"a":lines})
        self.assertEqual(result,{(1,0,0):1.15,(1,1,0):1.15,(2,1,0):0.3})
        with self.assertRaises(ContractError):
            grid.resources(q,["a"],{"a":[(2,1,0,3,1,0)]})

    def test_local_access_only_does_not_reserve_global_tracks(self):
        self.m["layers"][1]["min_area"] = 400
        grid = _Grid(self.m,self.meta)
        parent = dict(cross_die=False, subnets=[dict(die=0)])
        for edge in [(0,1,0,1,1,0), (1,1,0,0,1,0)]:
            self.assertEqual(grid.resources(parent, ["a"], {"a":[edge]}), {})

    def test_a_blocked_track_does_not_incur_a_via_landing_charge(self):
        self.m["layers"][1]["min_area"] = 400
        self.m["obstacles"].append(dict(layer=1,bounds=[60,70,39,41]))
        grid = _Grid(self.m,self.meta)
        result = grid.resources(dict(subnets=[dict(die=0)]),["a"],{"a":[(0,1,0,1,1,0)]})
        self.assertEqual(result,{(1,1,0):0.15})

    def test_new_overflow_expands_only_affected_neighbors(self):
        d = self.delta(expand={"c"})
        path = self.engine/"joint.routes"
        self.assertFalse(overflow_neighbors(d,self.m,self.meta,d.previous,path))
        rerouted = self.root/"attempt.routes"
        rerouted.write_text(path.read_text().replace("1 0 1 1 1 1","1 0 0 1 1 0"))
        self.assertEqual(overflow_neighbors(d,self.m,self.meta,d.previous,rerouted),{"a"})
        self.assertEqual(self.delta(expand={"a","c"}).active,{"a","c"})
        with self.assertRaises(ContractError):
            self.delta(expand={"stale"})

    def test_checkpoint_must_be_complete_consistent_and_compatible(self):
        self.meta["profile"]["drt_gcell_pitch_um"] = 0.09
        with self.assertRaisesRegex(ContractError,"profile"):
            self.delta()
        self.meta["profile"]["drt_gcell_pitch_um"] = 0.1
        for name in ("joint.rc","joint.routes","joint.out.local","joint.out.points","joint.problem","route_plan.json"):
            path = self.engine/name
            content = path.read_bytes()
            path.write_bytes(content+b"stale")
            with self.subTest(name=name), self.assertRaisesRegex(ContractError,"Stale"):
                self.delta()
            path.write_bytes(content)
        (self.engine/"joint.rc").unlink()
        with self.assertRaisesRegex(ContractError,"joint.rc"):
            self.delta()


if __name__ == "__main__":
    unittest.main()
