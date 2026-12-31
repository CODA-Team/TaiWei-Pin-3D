"""Geometry and transfer failures that must prevent a F3DGR handoff."""
import sys
import json
import re
import unittest
from pathlib import Path

sys.path.insert(0,str(Path(__file__).resolve().parents[2]/"scripts_3droute"))
from contract import (ContractError, grid_for_sites, required_site_pitch,
                      thin_tracks, track_model, transform_box, validate_plan)
from assemble import Connectivity
from odb_adapter import drt_grid_bounds, drt_grid_pitch


class F3DGRGeometryTests(unittest.TestCase):
    def test_access_cut_spacing_controls_site_pitch(self):
        # hb_layer alone allows 1.0 um, via9 access needs 1.68 um. Round to
        # existing 1.6 um tracks; do not create fictitious off-track sites.
        boxes=[("hb",[-400,400,-400,400]),("via9",[-400,400,-400,400])]
        self.assertEqual(required_site_pitch(boxes,{"hb":200,"via9":880}),[1680,1680])
        self.assertEqual(thin_tracks([95,1695,3295,4895],1680),[95,3295])

    def test_site_grid_retains_each_physical_coordinate(self):
        self.assertEqual(grid_for_sites([100,700,900],0,1000),[0,400,800,1000])
        with self.assertRaises(ContractError):
            grid_for_sites([0,700],0,1000)

    def test_drt_grid_does_not_expand_exact_upper_boundary(self):
        merged={"layers":[{}, {"pitch":10}],"die_region":[0,1000,0,1000]}
        profile={"drt_gcell_track_count":15}
        self.assertEqual(drt_grid_bounds(merged,profile,[150,300,301,449]),[150,300,300,450])

    def test_nonuniform_asap_tracks_are_not_filled_with_phantom_tracks(self):
        tracks=[45,81,117,153,189,225,270,315,351]
        model=track_model(tracks,36)
        self.assertEqual(model["track_coordinates"],tracks)
        self.assertEqual(model["pitch"],36)
        self.assertEqual(model["track_count"],9)
        self.assertNotIn(261,model["track_coordinates"])
        self.assertNotIn("track_coordinates",track_model([95,285,475],190))

    def test_asap_grid_pitch_is_independent_of_nonuniform_m2_tracks(self):
        merged={"dbu":1000,"layers":[{}, {"pitch":36}]}
        self.assertEqual(drt_grid_pitch(merged,{"drt_gcell_pitch_um":1.1}),1100)
        with self.assertRaisesRegex(ContractError,"integer number of database units"):
            drt_grid_pitch(merged,{"drt_gcell_pitch_um":1.1005})
        self.assertEqual(drt_grid_pitch({"layers":[{}, {"pitch":380}]},{"drt_gcell_track_count":15}),5700)

    def test_asap_profile_matches_real_technology_stack_and_vias(self):
        platform=Path(__file__).resolve().parents[2]/"platforms/asap7_3D"
        profile=json.loads((platform/"f3dgr.json").read_text())
        technology=(platform/"lef/asap7_3D.lef").read_text()
        layers=re.findall(r"(?m)^LAYER\s+(\S+)\s*\n\s*TYPE ROUTING\s*;",technology)
        self.assertEqual(profile["bottom_layers"]+profile["top_layers"],layers)
        for name in [profile["hbt_via"],*profile["hbt_access_vias"]]:
            self.assertRegex(technology,rf"(?m)^VIA {re.escape(name)}\s")
        self.assertEqual(required_site_pitch(
            [("hb_layer",[-16,16,-16,16]),("HBM_B",[-27,27,-16,16]),("HBM_T",[-16,16,-27,27])],
            {"hb_layer":968,"HBM_B":32,"HBM_T":32}),[1000,1000])

    def test_mirrored_rotated_obstruction(self):
        self.assertEqual(transform_box([1,3,2,4],"MXR90",[10,20]),[12,14,21,23])
        self.assertEqual(transform_box([1,3,2,4],"MY",[10,20]),[7,9,22,24])

    def test_geometric_check_requires_actual_via(self):
        graph=Connectivity(100)
        a=graph.add("M10",[0,100,0,100])
        b=graph.add("M9_m",[0,100,0,100])
        self.assertNotEqual(graph.root(a),graph.root(b))
        graph.group([("M10",[20,80,20,80]),("M9_m",[20,80,20,80])])
        self.assertEqual(graph.root(a),graph.root(b))
        detached=graph.add("M9_m",[101,150,0,100])
        self.assertNotEqual(graph.root(b),graph.root(detached))


class F3DGRContractTests(unittest.TestCase):
    def setUp(self):
        self.metadata={"pins":{"0:0":{"die":0},"1:0":{"die":1}},
                       "sites":[{"id":"site","x":100,"y":200,"blocked":False}]}
        self.merged={"nets":[{"index":0,"name":"parent","pins":[[0,0],[1,0]],"terminal_removed":True}]}
        self.plan={"parents":[{"index":0,"name":"parent","subnets":[
            {"name":"parent","die":0,"pins":[[0,0],[0,-1]]},
            {"name":"parent","die":1,"pins":[[1,0],[0,-1]]}]}],
            "terminals":[{"id":0,"site_id":"site","position":[100,200]}]}
        self.routed={"terminals":[{}]}

    def test_same_parent_name_allowed_in_two_private_dies(self):
        self.assertEqual(validate_plan(self.metadata,self.merged,self.plan,self.routed),{0:0})

    def test_lost_original_pin_rejected(self):
        self.plan["parents"][0]["subnets"][1]["pins"]=[[0,-1]]
        with self.assertRaisesRegex(ContractError,"lost or duplicated"):
            validate_plan(self.metadata,self.merged,self.plan,self.routed)

    def test_blocked_site_rejected(self):
        self.metadata["sites"][0]["blocked"]=True
        with self.assertRaisesRegex(ContractError,"blocked or unknown"):
            validate_plan(self.metadata,self.merged,self.plan,self.routed)

    def test_shifted_hbt_rejected(self):
        self.plan["terminals"][0]["position"]=[101,200]
        with self.assertRaisesRegex(ContractError,"moved off"):
            validate_plan(self.metadata,self.merged,self.plan,self.routed)

    def test_one_sided_hbt_rejected(self):
        self.plan["parents"][0]["subnets"][1]["pins"]=[[1,0]]
        with self.assertRaisesRegex(ContractError,"both dies"):
            validate_plan(self.metadata,self.merged,self.plan,self.routed)

    def test_old_engine_cannot_silently_drop_nonuniform_tracks(self):
        self.merged["layers"]=[{"name":"M2","track_coordinates":[45,81,117,153,189,225,270]}]
        self.routed["layers"]=[{"name":"M2"}]
        with self.assertRaisesRegex(ContractError,"dropped or changed exact nonuniform tracks"):
            validate_plan(self.metadata,self.merged,self.plan,self.routed)


if __name__ == "__main__":
    unittest.main()
