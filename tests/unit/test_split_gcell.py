"""Per-die DRT grids must not change GR discretization or physical tracks."""
import contextlib
import copy
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts_3droute"))
import odb_adapter as adapter
from contract import ContractError
from f3dgr import grids
from f3dgr_joint import layout
from run_f3dgr import arguments


class SplitGridTests(unittest.TestCase):
    def setUp(self):
        self.merged = {"dbu": 1000, "layers": [{}, {"pitch": 190}] + [{} for _ in range(15)],
                       "boundary": 10, "die_region": [0, 16000, 0, 16000]}
        self.profile = {"drt_gcell_track_count": 15, "top_drt_gcell_pitch_um": 1.89}

    def resolve(self, profile, **overrides):
        data = {"profile": profile, "drt_grid_overrides": overrides}
        return tuple(adapter.drt_grid_pitch(self.merged, adapter.drt_view_profile(self.merged, data, view))
                     for view in (0, 1, None))

    def test_mixed_profile_independent_overrides(self):
        self.assertEqual(self.resolve(self.profile), (2850, 1890, 1890))
        self.assertEqual(self.resolve(self.profile, bottom_drt_gcell_pitch_um="2.40"), (2400, 1890, 1890))
        self.assertEqual(self.resolve(self.profile, top_drt_gcell_pitch_um="1.08"), (2850, 1080, 1080))
        self.assertEqual(self.resolve(self.profile, bottom_drt_gcell_pitch_um="2.40",
                                      top_drt_gcell_pitch_um="3.00"), (2400, 3000, 2400))

    def test_implicit_top_survives_bottom_override_in_split_and_stack(self):
        for profile, expected in [({"drt_gcell_track_count": 15}, 2850),
                                  ({"drt_gcell_pitch_um": 1.1}, 1100)]:
            with self.subTest(profile=profile):
                self.assertEqual(self.resolve(profile, bottom_drt_gcell_pitch_um="3.20"),
                                 (3200, expected, expected))
                self.assertEqual(self.resolve(profile, bottom_drt_gcell_pitch_um="1.00"),
                                 (1000, expected, 1000))

    def test_grid_override_changes_guide_snap_only(self):
        snapshot = copy.deepcopy((self.merged, self.profile))
        gr = layout(self.merged, self.profile)
        fixed = [grids(self.merged, self.profile, i) for i in (0, 1)]
        metadata = {"profile": self.profile, "drt_grid_overrides": {
            "bottom_drt_gcell_pitch_um": "2.4", "top_drt_gcell_pitch_um": "1.08"}}
        bounds = [2433, 2600, 2444, 2666]
        for side, expected in [(0, [2400, 4800, 2400, 4800]), (1, [2160, 3240, 2160, 3240])]:
            view = adapter.drt_view_profile(self.merged, metadata, side)
            self.assertEqual(adapter.drt_grid_bounds(self.merged, view, bounds), expected)
        self.assertEqual(layout(self.merged, self.profile), gr)
        self.assertEqual([grids(self.merged, self.profile, i) for i in (0, 1)], fixed)
        self.assertEqual((self.merged, self.profile), snapshot)

    def test_last_native_tile_absorbs_remainder(self):
        self.merged["die_region"] = [0, 16581, 0, 16581]
        for box, expected in [
                ([15000, 16200, 15000, 16200], [11400, 16581, 11400, 16581]),
                ([10900, 11400, 11400, 11401], [8550, 11400, 11400, 16581])]:
            self.assertEqual(adapter.drt_grid_bounds(self.merged, self.profile, box, split=True), expected)
        with self.assertRaisesRegex(ContractError, "outside"):
            adapter.drt_grid_bounds(self.merged, self.profile, [16600, 16610, 100, 200], split=True)

    def test_reject_stale_m10_tracks_before_planning(self):
        profile = ROOT / "platforms/asap7_nangate45_3D/f3dgr.json"
        config = adapter.read_json(profile)
        db, block = Mock(), Mock()
        block.getDbUnitsPerMicron.return_value = 1000
        tech = db.getTech.return_value
        layers = []
        for name in config["bottom_layers"] + config["top_layers"]:
            layer = Mock()
            layer.getName.return_value = name
            layer.getType.return_value = "ROUTING"
            layers.append(layer)
        tech.getLayers.return_value = layers
        with tempfile.TemporaryDirectory() as root, patch.multiple(adapter,
                read_database=Mock(return_value=(db, block)),
                layer_record=Mock(side_effect=lambda *_: {"pitch": 1600, "direction": 1})):
            with self.assertRaisesRegex(ContractError, "M10 X tracks"):
                adapter.export(dict(profile=profile, drt_mode="split", input_def="old.def", lefs=[], work_dir=root))

    def test_invalid_dbu_cannot_hide_behind_smaller_stack_grid(self):
        with self.assertRaisesRegex(ContractError, "integer"):
            adapter.drt_view_profile(self.merged, {"profile": self.profile,
                "drt_grid_overrides": {"bottom_drt_gcell_pitch_um": "2.8501"}}, None)

    def test_cli_overrides_environment_per_die_and_rejects_bad_input(self):
        base = ["--platform", "asap7_nangate45_3D", "--check-tools"]
        with patch.dict(os.environ, {"F3DGR_BOTTOM_GCELL_UM": "2.40", "F3DGR_TOP_GCELL_UM": "1.08"},
                        clear=True):
            args = arguments(base + ["--f3dgr-bottom-gcell-um", "3.0"])
            self.assertEqual((args.f3dgr_bottom_gcell_um, args.f3dgr_top_gcell_um), ("3.0", "1.08"))
            args = arguments(base + ["--f3dgr-top-gcell-um", "1.90"])
            self.assertEqual((args.f3dgr_bottom_gcell_um, args.f3dgr_top_gcell_um), ("2.40", "1.90"))
            for value in ("NaN", "bad", "-1", "0", "Inf"):
                with self.subTest(value=value), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                    arguments(base + ["--f3dgr-bottom-gcell-um", value])

    def test_export_keeps_gr_profile_and_records_effective_drt_pitches(self):
        profile_path = ROOT / "platforms/asap7_nangate45_3D/f3dgr.json"
        profile = json.loads(profile_path.read_text())
        db, block, net = Mock(), Mock(), Mock()
        layers = []
        for name in profile["bottom_layers"] + profile["top_layers"]:
            layer = Mock()
            layer.getName.return_value = name
            layer.getType.return_value = "ROUTING"
            layers.append(layer)
        db.getTech.return_value.getLayers.return_value = layers
        block.getDbUnitsPerMicron.return_value = 1000
        block.getInsts.return_value = []
        terms = [Mock(), Mock()]
        for term, name in zip(terms, ("in", "out")):
            term.getName.return_value = name
        block.getBTerms.return_value = terms
        block.getNets.return_value = [net]
        net.getITerms.return_value = []
        net.getBTerms.return_value = terms
        net.getName.return_value = "n"
        net.isSpecial.return_value = False
        net.getNonDefaultRule.return_value = None
        sites = [{"id": 0, "x": 2095, "y": 464, "blocked": False}]
        overrides = {"bottom_drt_gcell_pitch_um": "2.4", "top_drt_gcell_pitch_um": "1.08"}
        with tempfile.TemporaryDirectory() as root, patch.multiple(adapter,
                read_database=Mock(return_value=(db, block)), bounds=Mock(return_value=self.merged["die_region"]),
                layer_record=Mock(side_effect=lambda *_: {"pitch": 190}),
                bterm_shapes=Mock(return_value=[{"layer": 1, "bounds": [0, 20, 0, 20]}]),
                physical_obstacles=Mock(return_value=[]),
                make_sites=Mock(return_value=(sites, [("hb_layer", [-16, 16, -16, 16])], []))):
            adapter.export(dict(profile=profile_path, input_def="cts.def", lefs=[], work_dir=root, **overrides))
            meta = adapter.read_json(Path(root) / "adapter.json")
            merged = adapter.read_json(Path(root) / "merged_design.json")
            summary = adapter.read_json(Path(root) / "export_summary.json")
        self.assertEqual(meta["profile"], profile)
        self.assertEqual(meta["sites"], sites)
        self.assertEqual(meta["drt_grid_overrides"], overrides)
        self.assertEqual(layout(merged, meta["profile"])[0], 1890)
        self.assertEqual((summary["drt_grid_pitch_dbu"], summary["top_drt_grid_pitch_dbu"]), (2400, 1080))

    def test_shell_forwards_both_overrides(self):
        script = """
        source test/common/flow_env.sh
        DESIGN_CONFIG_3D=designs/asap7_nangate45_3D/gcd/config.mk
        DESIGN_NICKNAME=gcd
        FLOW_VARIANT=split_test
        F3DGR_BOTTOM_GCELL_UM=2.40
        F3DGR_TOP_GCELL_UM=1.08
        make() { printf '%s\\n' "$@"; }
        run_make ord-route
        """
        lines = subprocess.check_output(["bash", "-c", script], cwd=ROOT, text=True).splitlines()
        self.assertIn("F3DGR_BOTTOM_GCELL_UM=2.40", lines)
        self.assertIn("F3DGR_TOP_GCELL_UM=1.08", lines)


if __name__ == "__main__":
    unittest.main()
