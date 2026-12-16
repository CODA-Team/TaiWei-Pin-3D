"""Verify the exchange boundary without EDA tools or process libraries."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]


class HybridFlow(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        for name in ("common/run_hybrid.sh", "common/run_stage.sh", "common/flow_env.sh",
                     "commercial/CDS_3D_NEW_FLOW.sh", "openroad/ORD_3D_NEW_FLOW.sh"):
            path = Path("test") / name
            (self.root / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / path, self.root / path)
        (self.root / "env.sh").touch()
        config = self.root / "designs/p_3D/d"
        config.mkdir(parents=True)
        (config / "config.mk").touch()
        (config / "config2d.mk").touch()
        self.src = self.root / "results/p_3D/d/src"
        self.src.mkdir(parents=True)
        self.dst = self.src.parent / "next"
        self.record = self.root / "calls"
        make = self.root / "make"
        make.write_text('#!/usr/bin/env bash\nprintf "%s %s %s\\n" "$USE_FLOW" "$FLOW_VARIANT" "$*" >> calls\n')
        make.chmod(0o755)
        self.env = {"PATH": f"{self.root}:{os.environ['PATH']}"}

    def launch(self, *args, ok=True, **env):
        result = subprocess.run(["bash", *args], cwd=self.root, env={**self.env, **env},
                                capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, ok, result.stdout + result.stderr)

    def run_steps(self, *targets, **kwargs):
        self.launch("test/common/run_hybrid.sh", "p_3D", "d", "src", "next", *targets, **kwargs)

    def seed(self, stem):
        for ext, body in (("def", "COMPONENTS 12 ;\nNETS 20 ;\n"), ("sdc", "clock"), ("v", "module")):
            (self.src / f"{stem}.{ext}").write_text(body)

    def test_swerv_hybrid_from_rtl(self):
        recipe = Path("experiment_scripts/HYBRID_SWERV.sh")
        (self.root / recipe.parent).mkdir()
        shutil.copyfile(ROOT / recipe, self.root / recipe)
        case = self.root / "designs/nangate45_3D/swerv_wrapper"
        case.mkdir(parents=True)
        for name in ("config2d.mk", "config.mk"):
            (case / name).touch()

        self.launch(str(recipe), "demo")
        calls = self.record.read_text().splitlines()
        targets = (
            "cds-synth cds-floorplan cds-io cds-2d-opt cds-tier-partition "
            "ord-3d-floorplan ord-3d-io ord-place-macro-upper ord-place-macro-bottom "
            "ord-3d-pdn-only ord-global-place ord-legalize cds-design-opt "
            "ord-cts ord-cts-post ord-route-global ord-route-detail ord-final"
        ).split()
        stages = [line for line in calls if not line.endswith("-show-config")]
        self.assertEqual([line.split()[-1] for line in stages], targets)
        for i, line in enumerate(stages):
            tool = "cadence" if targets[i].startswith("cds-") else "openroad"
            self.assertTrue(line.startswith(f"{tool} demo "), line)
            config = "config2d.mk" if i < 5 else "config.mk"
            self.assertIn(f"DESIGN_CONFIG=designs/nangate45_3D/swerv_wrapper/{config} ", line)

        self.launch(str(recipe), "demo", ok=False)
        self.assertEqual(self.record.read_text().splitlines(), calls)

    def test_legal_placement_to_pre_cts_and_back(self):
        self.seed("3_legalize")
        (self.src / "3_legalize.odb").write_text("foreign db")
        (self.src / "2_floorplan.sdc").write_text("wrong sdc")
        self.run_steps("cds-design-opt", "ord-cts", "ord-cts-post")
        lines = self.record.read_text().splitlines()
        self.assertEqual([l.split()[0] for l in lines], ["cadence", "openroad", "openroad"])
        self.assertEqual([l.split()[-1] for l in lines],
                         ["cds-design-opt", "ord-cts", "ord-cts-post"])
        self.assertNotIn("CDS_DESIGN_OPT_ARGS=", lines[0])
        self.assertEqual({p.suffix for p in self.dst.iterdir()}, {".def", ".v", ".sdc"})
        self.assertEqual((self.dst / "3_legalize.sdc").read_text(), "clock")

    def test_openroad_legalization_precedes_innovus_design_opt(self):
        self.seed("2_floorplan")
        self.run_steps("ord-global-place", "ord-legalize", "cds-design-opt",
                       CDS_DESIGN_OPT_ARGS="-hold", TIER_ALLOW_NET="all")
        calls = self.record.read_text().splitlines()
        self.assertEqual([line.split()[-1] for line in calls],
                         ["ord-global-place", "ord-legalize", "cds-design-opt"])
        self.assertIn("CDS_DESIGN_OPT_ARGS=-hold", calls[-1])
        self.assertIn("TIER_ALLOW_NET=all", calls[-1])

    def test_cds_gp_can_feed_openroad_design_opt_directly(self):
        self.seed("2_floorplan")
        self.run_steps("cds-global-place", "ord-design-opt")
        self.assertEqual([line.split()[-1] for line in self.record.read_text().splitlines()],
                         ["cds-global-place", "ord-design-opt"])

    def test_cds_place_to_openroad_cts(self):
        self.seed("3_place")
        self.run_steps("ord-cts", "ord-cts-post")
        self.assertIn("openroad next", self.record.read_text())
        self.assertEqual((self.dst / "3_place.def").read_bytes(), (self.src / "3_place.def").read_bytes())

    def test_reject_missing_data_and_skipped_legalization_before_writes(self):
        self.seed("2_floorplan")
        self.seed("3_global_place")
        self.run_steps("ord-global-place", "cds-design-opt", ok=False)
        self.run_steps("cds-global-place", "ord-legalize", ok=False)
        self.run_steps("ord-global-place", ok=False)
        self.run_steps("ord-legalize", ok=False)
        self.run_steps("cds-legalize", "ord-cts", ok=False)
        self.run_steps("cds-design-opt", ok=False)
        self.run_steps("ord-design-opt", ok=False)
        self.run_steps("clean_all", ok=False)
        self.seed("3_legalize")
        for body in ("COMPONENTS 0 ;\nNETS 2 ;\n", "COMPONENTS 20 ;\nSPECIALNETS 4 ;\n"):
            (self.src / "3_legalize.def").write_text(body)
            self.run_steps("ord-design-opt", ok=False)
        self.seed("3_legalize")
        (self.src / "3_legalize.incomplete").touch()
        self.run_steps("cds-design-opt", ok=False)
        self.assertFalse(self.record.exists())
        self.assertFalse(self.dst.exists())

    def test_existing_variant_is_untouched(self):
        self.seed("3_place")
        self.dst.mkdir()
        old = self.dst / "3_place.odb"
        old.write_text("previous run")
        self.run_steps("ord-cts", ok=False)
        self.assertEqual(old.read_text(), "previous run")
        self.assertFalse(self.record.exists())

    def test_cadence_partition_includes_mapping(self):
        args = ["test/commercial/CDS_3D_NEW_FLOW.sh", "p_3D", "next", "cadence", "d"]
        for end, expected in (("cds-3d-floorplan", ["cds-tier-partition", "cds-3d-floorplan"]),
                              ("cds-pre", ["cds-tier-partition"])):
            self.launch(*args, START_FROM="cds-tier-partition", STOP_AFTER=end)
            self.assertEqual([line.split()[-1] for line in self.record.read_text().splitlines()], expected)
            self.record.unlink()

    def test_cadence_inclusive_stage_range(self):
        args = ["test/commercial/CDS_3D_NEW_FLOW.sh", "p_3D", "next", "cadence", "d"]
        self.launch(*args, START_FROM="cds-global-place", STOP_AFTER="cds-design-opt")
        calls = [line.split()[-1] for line in self.record.read_text().splitlines()]
        self.assertEqual(calls, ["cds-place-init", "cds-global-place-rounds", "cds-design-opt"])

    def test_invalid_range_does_not_clean_or_copy(self):
        args = ["test/commercial/CDS_3D_NEW_FLOW.sh", "p_3D", "next", "cadence", "d"]
        self.launch(*args, STOP_AFTER="cds-typo", ok=False)
        self.launch(*args, START_FROM="cds-cts", STOP_AFTER="cds-global-place", ok=False)
        self.launch(*args, REUSE_2DPART_FROM_VARIANT="src", STOP_AFTER="cds-io", ok=False)
        self.assertFalse(self.record.exists())
        self.assertFalse(self.dst.exists())

    def test_cadence_preflight_before_clean(self):
        args = ["test/commercial/CDS_3D_NEW_FLOW.sh", "p_3D", "next", "cadence", "d"]
        self.launch(*args, STOP_AFTER="cds-preplace")
        calls = [line.split()[-1] for line in self.record.read_text().splitlines()]
        self.assertEqual(calls, ["cds-show-config", "cds-show-config", "clean_all",
                                 "cds-synth", "cds-floorplan", "cds-io", "cds-2d-opt"])

    def test_partition_is_portable_in_both_directions(self):
        for f in ("1_synth.sdc", "2_3_physical_synth.def", "2_3_physical_synth.v", "partition.txt"):
            (self.src / f).write_text("source " + f)
        for tool, script, first in [("cadence", "commercial/CDS_3D_NEW_FLOW.sh", "cds-pre"),
                                    ("openroad", "openroad/ORD_3D_NEW_FLOW.sh", "ord-pre")]:
            args = ["test/" + script, "p_3D", tool, tool, "d"]
            marker = self.src / "2_3_physical_synth.incomplete"
            marker.touch()
            self.launch(*args, ok=False, REUSE_2DPART_FROM_VARIANT="src")
            self.assertFalse(self.record.exists())
            marker.unlink()
            self.launch(*args, REUSE_2DPART_FROM_VARIANT="src")
            calls = [l.split()[-1] for l in self.record.read_text().splitlines()]
            if tool == "openroad":
                self.assertEqual(calls[:3], ["ord-check-design-opt", "clean_all", first])
            else:
                self.assertEqual(calls[0], first)
            self.assertNotIn("cds-synth", calls)
            self.assertNotIn("ord-synth", calls)
            self.record.unlink()
            for f in self.src.iterdir():
                self.assertEqual((self.src.parent / tool / f.name).read_bytes(), f.read_bytes())


if __name__ == "__main__":
    unittest.main()
