"""Exercise the Tcl flow with deterministic mock geometry, timing and RSZ edits."""
from pathlib import Path
import subprocess
import unittest


class PlacementTests(unittest.TestCase):
    def test_placement_scripts(self):
        folder = Path(__file__).resolve().parent / "placement"
        for name in ("gp_options", "relative_gp", "seed_penalty", "global_place",
                     "design_opt", "stack_rc", "physical_synth"):
            with self.subTest(script=name):
                result = subprocess.run(["tclsh", str(folder / f"{name}.test.tcl")],
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
