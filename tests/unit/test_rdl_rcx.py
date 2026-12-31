"""Structural and table provenance checks for the experimental RDL RCX deck."""

import itertools
import tempfile
import unittest
from pathlib import Path

from scripts_3droute.rdl_rcx import generate


PLATFORMS = Path(__file__).resolve().parents[2] / "platforms"
SOURCE = PLATFORMS / "asap7_nangate45_3D/asap7_nangate45_3D.rcx_patterns.rules"
ASAP7 = PLATFORMS / "asap7_3D/asap7_3D.rcx_patterns.rules"


def tables(path):
    chunks = path.read_text().split("END DensityModel")[0].split("Metal ")[1:]
    return dict(chunk.split("\n", 1) for chunk in chunks)


class RdlRcxTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.target = Path(tmp.name) / "rdl.rules"

    def test_full_deck_keeps_original_tables(self):
        generate(SOURCE, self.target)
        text = self.target.read_text()
        self.assertIn("\nLayerCount 18\n", text)
        self.assertTrue(text.endswith("END DensityModel 0\n"))
        self.assertEqual(text.count("\nMetal "), 1552)
        new = tables(self.target)
        self.assertEqual(len(new), 1552)
        for lo, m, hi in itertools.combinations(range(1, 19), 3):
            self.assertIn(f"{m} OVER {lo} UNDER {hi}", new)
        for key, samples in tables(SOURCE).items():
            shifted = " ".join(str(int(x) + 2) if x.isdigit() and int(x) > 10 else x
                               for x in key.split())
            self.assertEqual(new[shifted], samples, key)

    def test_hbm_and_adjacent_wire_contexts(self):
        generate(SOURCE, self.target)
        new, donor, old = tables(self.target), tables(ASAP7), tables(SOURCE)
        for key, reference in [
            ("11 RESOVER 0", "8 RESOVER 0"),
            ("12 RESOVER 0", "9 RESOVER 0"),
            ("11 OVER 10 UNDER 12", "8 OVER 7 UNDER 9"),
            ("12 OVER 11 UNDER 13", "9 OVER 8 UNDER 10"),
            ("13 OVER 12 UNDER 14", "10 OVER 9 UNDER 11"),
            ("11 DIAGUNDER 18", "8 DIAGUNDER 15"),
        ]:
            self.assertEqual(new[key], donor[reference], key)
        self.assertEqual(new["10 OVER 9 UNDER 11"], old["10 OVER 9 UNDER 11"])
        self.assertEqual(new["10 UNDER 12"], old["10 UNDER 11"])

    def test_rejects_incomplete_rules_and_in_place_conversion(self):
        source = self.target.with_name("copy.rules")
        source.write_text(SOURCE.read_text())
        with self.assertRaisesRegex(ValueError, "separate"):
            generate(source, source)
        source.write_text(source.read_text().replace("Metal 8 UNDER 9\n", "", 1))
        with self.assertRaisesRegex(ValueError, "metal sections"):
            generate(source, self.target)
        self.assertFalse(self.target.exists())
