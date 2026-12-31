"""Guard the boundary between the experimental interposer view and real CTS."""
import json
from pathlib import Path
import re
import tempfile
import unittest

from scripts_3droute import rdl

DEF = """UNITS DISTANCE MICRONS 1000 ;
DIEAREA ( 0 0 ) ( 16581 16581 ) ;
TRACKS X 1695 DO 10 STEP 1600 LAYER M10 ;
TRACKS X 12 DO 345 STEP 48 LAYER M6_m ;
NONDEFAULTRULES 1 ;
    - CTS_NDR_0
      + LAYER M10 WIDTH 800 SPACING 1600
      + LAYER M6_m WIDTH 32 SPACING 64
    ;
END NONDEFAULTRULES
"""


class RDLTest(unittest.TestCase):
    def test_cts_only_adds_tracks_and_clock_rules(self):
        output, inserts = rdl.stage_def(DEF)
        self.assertEqual(len(inserts), 6)
        for name in rdl.RDL:
            for axis in "XY":
                self.assertIn(f"TRACKS {axis} 16 DO 21 STEP 800 LAYER {name} ;\n", inserts)
            self.assertIn(f"      + LAYER {name} WIDTH 32 SPACING 64\n", inserts)
        for s in inserts:
            output = output.replace(s, "")
        self.assertEqual(output, DEF)

    def test_fail_closed(self):
        for text in [DEF.replace("CTS_NDR_0", "unknown"), DEF.replace("1000", "2000"),
                     DEF.replace("0 0", "10 10"), rdl.stage_def(DEF)[0]]:
            with self.assertRaises(ValueError):
                rdl.stage_def(text)

    def test_view(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            for ext in ["def", "sdc", "v"]:
                (base / ("4_cts." + ext)).write_text(DEF if ext == "def" else ext)
            out = base / "experiment"
            rdl.prepare(base, out)
            with self.assertRaises(FileExistsError):
                rdl.prepare(base, out)
            self.assertEqual((base / "4_cts.def").read_text(), DEF)
            view = out / "rdl"
            prof = json.loads((view / "f3dgr.json").read_text())
            self.assertNotIn("bottom_access_stack", prof)
            self.assertEqual(prof["bottom_layers"][-2:], ["M10", "HBM_B"])
            self.assertEqual(prof["top_layers"][:2], ["HBM_T", "M6_m"])
            self.assertEqual(round(prof["top_drt_gcell_pitch_um"] * 1000) % 270, 0)
            self.assertGreater(prof["top_drt_gcell_pitch_um"], 1.695)
            rel = f"lef/{rdl.P}.lef"
            lef = (view / rel).read_text()
            old = (rdl.BASE / rel).read_text()
            for name in re.findall(r"^LAYER (\S+)$", old, re.M):
                self.assertEqual(rdl.block(lef, "LAYER", name), rdl.block(old, "LAYER", name))
            self.assertEqual(lef.count("TYPE ROUTING ;"), 18)
            for via, layers in [
                ("VIA10_HBM_B", ["M10", "V_HB_B", "HBM_B"]),
                ("hb_layer_0", ["HBM_B", "hb_layer", "HBM_T"]),
                ("VIAHBM_T_6_m", ["HBM_T", "V_HB_T", "M6_m"]),
            ]:
                self.assertEqual(re.findall(r"  LAYER (\S+) ;", rdl.block(lef, "VIA", via)), layers)
            rule = rdl.block(lef, "VIARULE", "hb_layerArray-0")
            self.assertIn("1.0 BY 1.0", rule)
            self.assertIn("1.6 BY 1.6", rdl.block(lef, "VIARULE", "HBM_B_M10"))
            self.assertNotIn("M10", rule)
            for name in ["HBM_B", "HBM_T"]:
                self.assertIn("make_tracks " + name + " ", (view / "make_tracks.tcl").read_text())
                self.assertIn("set_layer_rc -layer " + name + " ", (view / "setRC.tcl").read_text())

    def test_m9_reference_preserves_top_tracks(self):
        reference, _ = rdl.stage_def(DEF, align_m9=True)
        self.assertIn("TRACKS Y 70 DO 21 STEP 800 LAYER HBM_B ;", reference)
        self.assertIn("TRACKS Y 16 DO 21 STEP 800 LAYER HBM_T ;", reference)
        with tempfile.TemporaryDirectory() as tmp:
            view = Path(tmp) / "tech"
            rdl.view_at(view, align_m9=True)
            self.assertEqual(json.loads((view / "f3dgr.json").read_text())["hbt_row_reference"], "M9")
            lef = (view / f"lef/{rdl.P}.lef").read_text()
            self.assertIn("OFFSET 0.016 0.070 ;", rdl.block(lef, "LAYER", "HBM_B"))
            self.assertIn("OFFSET 0.016 0.016 ;", rdl.block(lef, "LAYER", "HBM_T"))
            self.assertIn("-y_offset 0.070", (view / "make_tracks.tcl").read_text())

    def test_independent_tracks_and_fixed_hbt_rules(self):
        pitch = rdl.RdlPitch(bottom_nm=1600, top_nm=1000)
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            for ext in ["def", "sdc", "v"]:
                (base / ("4_cts." + ext)).write_text(DEF if ext == "def" else ext)
            out = base / "exp"
            rdl.prepare(base, out, align_m9=True, pitch=pitch)
            staged = (out / "4_cts.def").read_text()
            self.assertIn("TRACKS X 16 DO 17 STEP 1000 LAYER HBM_T ;", staged)
            self.assertIn("TRACKS Y 70 DO 11 STEP 1600 LAYER HBM_B ;", staged)
            view = out / "rdl"
            tracks = (view / "make_tracks.tcl").read_text()
            lef = (view / f"lef/{rdl.P}.lef").read_text()
            meta = json.loads((view / "manifest.json").read_text())
            self.assertEqual(meta["track_pitch_nm"], {"HBM_B": 1600, "HBM_T": 1000})
            for name, step, offset in [("HBM_B", "1.600", "0.070"), ("HBM_T", "1.000", "0.016")]:
                self.assertIn(f"PITCH {step} ;", rdl.block(lef, "LAYER", name))
                self.assertIn(f"make_tracks {name} -x_offset 0.016 -x_pitch {step} -y_offset {offset} -y_pitch {step}", tracks)
            native = (rdl.BASE / f"lef/{rdl.P}.lef").read_text()
            for layer in ("M9", "M10", "via9", "via8", "hb_layer"):
                self.assertEqual(rdl.block(native, "LAYER", layer), rdl.block(lef, "LAYER", layer))
            self.assertNotIn("bottom_access_stack", json.loads((view / "f3dgr.json").read_text()))
            for insertion in meta["insertions"]:
                staged = staged.replace(insertion, "")
            self.assertEqual(staged, DEF)

    def test_pitch_respects_width_and_drt_grid(self):
        for invalid in (0, 63, 1891, 800.5):
            with self.assertRaises(ValueError):
                rdl.RdlPitch(top_nm=invalid)
            with self.assertRaises(ValueError):
                rdl.RdlPitch(bottom_nm=invalid)
