"""Check the public GUI command without an X server or EDA license."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]


class OpenGui(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        (self.root / "test").mkdir()
        shutil.copytree(ROOT / "test/common", self.root / "test/common")
        (self.root / "env.sh").touch()
        case = self.root / "designs/p_3D/core"
        case.mkdir(parents=True)
        for config in ("config.mk", "config2d.mk"):
            (case / config).touch()
        self.results = self.root / "results/p_3D/core/demo"
        (self.results / "handoffs").mkdir(parents=True)

    def check(self, target, *options, ok=True):
        cmd = ["bash", "test/common/open_gui.sh", "p_3D", "demo", "core", target,
               *options, "--check"]
        run = subprocess.run(cmd, cwd=self.root, env={"PATH": os.environ["PATH"]},
                             text=True, capture_output=True)
        self.assertEqual(run.returncode == 0, ok, run.stdout + run.stderr)
        self.assertFalse((self.root / "logs").exists())
        return run.stdout + run.stderr

    def files(self, *names):
        for name in names:
            (self.results / name).write_text("data")

    def manifest(self, stage, **paths):
        fields = " ".join(f"{key} {self.results / name}" for key, name in paths.items())
        (self.results / f"handoffs/{stage}.tcl").write_text(
            "namespace eval ::handoff {}\n"
            f"set ::handoff::record {{stage {stage} {fields}}}\n"
        )

    def test_odb_is_bound_to_its_own_sdc(self):
        self.files("5_1_grt.odb", "5_1_grt.sdc", "4_cts.def", "4_cts.sdc")
        self.assertIn("5_1_grt.odb", self.check("ord-route-global"))
        self.assertIn("4_cts.def", self.check("ord-route-global", "--input"))
        (self.results / "5_1_grt.sdc").unlink()
        self.assertIn("5_1_grt.sdc", self.check("ord-route-global", ok=False))

    def test_refuse_stale_and_empty_outputs(self):
        self.files("3_legalize.odb", "3_legalize.sdc", "3_legalize.incomplete")
        self.assertIn("incomplete", self.check("ord-legalize", ok=False))
        (self.results / "3_legalize.incomplete").unlink()
        (self.results / "3_legalize.odb").write_bytes(b"")
        self.assertIn("empty", self.check("ord-legalize", ok=False))

    def test_2d_uses_synthesis_constraints(self):
        self.files("2_3_physical_synth.odb", "1_synth.sdc")
        output = self.check("ord-2d-opt")
        self.assertIn("config2d.mk", output)
        self.assertIn("1_synth.sdc", output)

    def test_cadence_output_never_borrows_the_input_netlist(self):
        self.files("in.def", "in.v", "in.sdc", "out.def", "out.sdc")
        self.manifest("design-opt", def_in="in.def", v_in="in.v", sdc_in="in.sdc",
                      def_out="out.def", v_out="out.v", sdc_out="out.sdc")
        self.assertIn("out.v", self.check("cds-design-opt", ok=False))
        self.assertIn("in.def", self.check("cds-design-opt", "--input"))
        self.files("out.v")
        self.assertIn("out.def", self.check("cds-design-opt"))

    def test_native_enc_and_group_boundary(self):
        self.files("cts.sdc", "cts.v", "3_place.v", "3_place.def", "3_place.sdc")
        (self.results / "cts.enc.dat").mkdir()
        self.manifest("cts-finalize", def_out="4_cts.def", v_out="cts.v",
                      sdc_out="cts.sdc", enc_out="cts.enc")
        self.manifest("cts-owner-tree", def_in="3_place.def", v_in="3_place.v",
                      sdc_in="3_place.sdc")
        self.assertIn("cts.enc.dat", self.check("cds-cts"))
        self.assertIn("3_place.def", self.check("cds-cts", "--input"))
        self.files("4_cts.incomplete")
        self.assertIn("incomplete", self.check("cds-cts", ok=False))

    def test_no_aliases_or_manifest_execution(self):
        for name in ("cts", "ord-place-init-upper", "cds-route-legacy", "file.tcl"):
            self.check(name, ok=False)
        (self.results / "handoffs/design-opt.tcl").write_text("file mkdir BAD\n")
        self.check("cds-design-opt", ok=False)
        self.assertFalse((self.root / "BAD").exists())
