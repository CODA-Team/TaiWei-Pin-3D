"""Regress the separation of bond positions, fixed pads, and access vias."""
import json
from pathlib import Path
import tempfile
import unittest

from scripts_3droute import direct_hbt as hbt
from scripts_3droute.contract import check_direct_hbts, thin_tracks


class DirectHbtTest(unittest.TestCase):
    def test_mixed_default_exposes_all_bottom_layers(self):
        p = json.loads((hbt.BASE / "f3dgr.json").read_text())
        self.assertNotIn("bottom_access_stack", p)
        self.assertEqual(p["bottom_layers"][-3:], ["M8", "M9", "M10"])
        self.assertEqual(p["hbt_access_vias"], ["VIA56_m"])
        self.assertGreaterEqual(p["top_drt_gcell_pitch_um"], 1.695)
        self.assertNotIn("direct_hbt_xy", p)

    def test_symmetric_cut_pitch_and_independent_m10_guard(self):
        lef = (hbt.BASE / "lef" / (hbt.P + ".lef")).read_text()
        cut = hbt.block(lef, "LAYER", "hb_layer")
        self.assertIn("WIDTH 0.032 ;", cut)
        self.assertIn("SPACING 0.968 ;", cut)
        self.assertIn("SPACING 1.0 BY 1.0 ;", hbt.block(lef, "VIARULE", "hb_layerArray-0"))
        self.assertIn("SAMENET hb_layer hb_layer 0.968 ;", lef)
        meta = {"profile": json.loads((hbt.BASE / "f3dgr.json").read_text()), "dbu": 1000}
        for x, y in [(2000, 0), (2000, 1024), (0, 2048)]:
            check_direct_hbts(meta, {"terminals": [{"position": [0, 0]}, {"position": [x, y]}]})
        with self.assertRaisesRegex(ValueError, "M10 landing"):
            check_direct_hbts(meta, {"terminals": [{"position": [0, 0]}, {"position": [0, 1024]}]})

    def test_experimental_lef_delta_is_local(self):
        with tempfile.TemporaryDirectory() as root:
            out = Path(root) / "direct"
            hbt.prepare(out)
            with self.assertRaises(FileExistsError):
                hbt.prepare(out)
            rel = "lef/" + hbt.P + ".lef"
            src, dst = [(base / rel).read_text() for base in (hbt.BASE, out)]
            self.assertIn("EXACTALIGNEDSPACING VERTICAL HB 0.968", dst)
            self.assertIn("SPACING 1.6 BY 1.0 ;", hbt.block(dst, "VIARULE", "hb_layerArray-0"))
            dst = hbt.replace_once(dst, "SAMENET hb_layer hb_layer 1.6 ;", "SAMENET hb_layer hb_layer 0.968 ;")
            for kind, name in [("LAYER", "hb_layer"), ("VIARULE", "hb_layerArray-0")]:
                dst = hbt.replace_once(dst, hbt.block(dst, kind, name), hbt.block(src, kind, name))
            self.assertEqual(dst, src)
            self.assertTrue(json.loads((out / "f3dgr.json").read_text())["direct_hbt_xy"])
            with self.assertRaises(ValueError):
                hbt.directional_lef(src.replace("WIDTH 0.032 ;", "WIDTH 0.040 ;"))

    def test_mask_respects_holes_and_stagger(self):
        ys = thin_tracks(list(range(16, 4000, 64)), 1000)
        self.assertEqual(ys, [16, 1040, 2064, 3088])
        for reverse, forbidden, expected in [(False, [], [0, 2]), (True, [], [1, 3]),
                                             (False, [0], [1, 3]), (True, [2], [1, 3])]:
            col = [dict(y=y, blocked=i in forbidden) for i, y in enumerate(ys)]
            hbt.mask_column(col, 1600, reverse)
            self.assertEqual([i for i, s in enumerate(col) if not s["blocked"]], expected)

    def test_actual_pair_guard_rejects_pad_conflict_despite_legal_cut(self):
        def pair(x, y):
            check_direct_hbts({"profile": {"direct_hbt_xy": True}, "dbu": 1000},
                              {"terminals": [{"position": [0, 0]}, {"position": [x, y]}]})
        for dx, dy, msg in [(1599, 0, "columns"), (0, 999, "cut spacing"),
                            (0, 1000, "M10 landing"), (0, 1024, "M10 landing")]:
            with self.assertRaisesRegex(ValueError, msg):
                pair(dx, dy)
        for dx, dy in [(1600, 0), (0, 1600), (1600, 1024), (0, 2048)]:
            pair(dx, dy)
