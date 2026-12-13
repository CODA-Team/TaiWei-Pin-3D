"""Cadence stage boundaries and comparison reports, without starting EDA tools."""
import csv
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
FLOW = "test/commercial/CDS_3D_NEW_FLOW.sh"
MATRIX = "test/commercial/CDS_3D_ALLOW_NET_MATRIX.sh"


class CadenceLauncher(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        for f in (FLOW, MATRIX, "test/common/flow_env.sh", "env.sh"):
            (self.root / f).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / f, self.root / f)
        case = self.root / "designs/demo_3D/tiny"
        case.mkdir(parents=True)
        for f in ("config.mk", "config2d.mk"):
            (case / f).touch()
        make = self.root / "make"
        make.write_text("""#!/usr/bin/env bash
set -eu
echo "${!#}" >> commands
if [[ "${!#}" == cds-restore ]]; then
  mkdir -p "$LOG_DIR"
  printf 'Upper_Bottom     17\nUpper_Bottom_IO     8\n' > "$LOG_DIR/innovus_final_summary.txt"
fi
""")
        make.chmod(0o755)
        self.env = {"PATH": f"{self.root}:{os.environ['PATH']}"}

    def invoke(self, *args, **options):
        return subprocess.run(["bash", *args], cwd=self.root, env={**self.env, **options},
                              text=True, capture_output=True)

    def test_tiered_postroute_eco_is_an_explicit_route_choice(self):
        for env, expected in [
            (dict(START_FROM="cds-route"), "cds-route"),
            (dict(START_FROM="cds-tiered-postroute-eco"), "cds-tiered-postroute-eco"),
            (dict(START_FROM="cds-cts-logs", CDS_ROUTE_TARGET="cds-tiered-postroute-eco"),
             "cds-tiered-postroute-eco"),
        ]:
            run = self.invoke(FLOW, "demo_3D", "trial", "cadence", "tiny", **env)
            self.assertEqual(run.returncode, 0, run.stderr)
            self.assertEqual((self.root / "commands").read_text().splitlines()[-2:],
                             [expected, "cds-restore"])
        bad = self.invoke(FLOW, "demo_3D", "test", "cadence", "tiny", CDS_ROUTE_TARGET="other")
        self.assertNotEqual(bad.returncode, 0)

    def test_experiment_scripts_share_launchers_and_propagate_failure(self):
        exp = self.root / "experiment_scripts"
        exp.mkdir()
        for name in ("CDS_2D_FLOW.sh", "CDS_3D_BATCH.sh"):
            shutil.copyfile(ROOT / exp.name / name, exp / name)
        result = self.invoke("experiment_scripts/CDS_2D_FLOW.sh", "demo_3D", "tiny", "ref")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        opts = dict(PLATFORMS="demo_3D", START_FROM="cds-design-opt", STOP_AFTER="cds-design-opt")
        batch = "experiment_scripts/CDS_3D_BATCH.sh"
        result = self.invoke(batch, "trial", "tiny", **opts)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.root / "commands").read_text().splitlines(),
                         ["cds-2d_flow", "cds-design-opt"])
        result = self.invoke(batch, "other", "tiny", "missing", **opts)
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue((self.root / "run_logs/new/cds_3d_demo_3D_missing_other.log").is_file())

    def test_io_to_macro_restart(self):
        result = self.invoke(FLOW, "demo_3D", "trial", "cadence", "tiny",
                             START_FROM="cds-3d-io", STOP_AFTER="cds-place-macro-bottom")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.root / "commands").read_text().splitlines(),
                         ["cds-3d-io", "cds-place-macro-upper", "cds-place-macro-bottom"])

    def test_pdn_is_a_single_restart_boundary(self):
        result = self.invoke(FLOW, "demo_3D", "trial", "cadence", "tiny",
                             START_FROM="cds-place-macro-bottom", STOP_AFTER="cds-place-init")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.root / "commands").read_text().splitlines(),
                         ["cds-place-macro-bottom", "cds-3d-pdn-only", "cds-place-init"])
        for suffix in ("bottom", "upper"):
            result = self.invoke(FLOW, "demo_3D", "trial", "cadence", "tiny",
                                 START_FROM=f"cds-3d-pdn-only-{suffix}")
            self.assertNotEqual(result.returncode, 0)

    def test_placement_boundaries(self):
        for start, expected in (
            ("cds-global-place", ["cds-place-init", "cds-global-place-rounds"]),
            ("cds-global-place-rounds", ["cds-global-place-rounds"]),
        ):
            commands = self.root / "commands"
            commands.write_text("")
            result = self.invoke(FLOW, "demo_3D", "trial", "cadence", "tiny",
                                 START_FROM=start, STOP_AFTER="cds-global-place")
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(commands.read_text().splitlines(), expected)

    def test_allow_net_matrix_only_varies_masks(self):
        result = self.invoke(MATRIX, MATRIX_CASES="demo_3D:tiny")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        path = self.root / "reports/compare_allow_net/cadence_cmp.csv"
        with path.open() as f:
            rows = list(csv.DictReader(f))
        self.assertEqual([row["allow_net_flow"] for row in rows], ["on", "off"])
        for row in rows:
            self.assertEqual(row["final_cross_upper_bottom"], "17")
            self.assertEqual(row["final_cross_upper_bottom_io"], "8")
        previous = path.read_bytes()
        result = self.invoke(MATRIX, MATRIX_CASES="demo_3D:tiny", MODE_MATRIX="legacy:on:on")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(path.read_bytes(), previous)


if __name__ == "__main__":
    unittest.main()
