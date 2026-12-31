"""Exercise F3DGR stage selection and Make overrides without design tools."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
LAUNCHER = "test/openroad/ORD_3D_NEW_FLOW.sh"
STAGE = "test/common/run_stage.sh"


class F3DGRShellTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory(prefix="joint launcher ")
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        for name in (LAUNCHER, STAGE, "test/common/flow_env.sh", "env.sh"):
            dest = self.root / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, dest)
        case = self.root / "designs/demo_3D/gcd"
        case.mkdir(parents=True)
        self.options = dict(
            ROUTE_BACKEND="f3dgr", F3DGR_MODE="joint", F3DGR_METAL_SHARING="1",
            F3DGR_REPAIR="1", F3DGR_INCREMENTAL="1", SKIP_GRT_REPAIR="0",
            F3DGR_DRT_MODE="stack", F3DGR_STACK_OPENROAD="/tools/stack build/openroad",
            F3DGR_JOINT_OPENROAD="/tools/joint build/openroad", F3DGR_CHECK_OPENROAD="/checks/ord",
            F3DGR_FLUTE_DIR="/lookup tables", F3DGR_TOP_GCELL_UM="1.08", F3DGR_BOTTOM_GCELL_UM="2.85",
            F3DGR_WORK_ROOT="/runs",
            ORFS_DIR="/tools/ORFS tree", OPENROAD_EXE="/tools/native openroad", F3DGR_EXE="/tools/fixed",
            OPENROAD_PYTHON_EXE="/tools/odb", F3DGR_DRT_ITERATIONS="20", F3DGR_MAX_DRC="0",
            F3DGR_PROFILE="/profiles/3D.json", NUM_CORES="16", RCX_RULES="/tech/stack.rules",
            DETAILED_ROUTE_ARGS="-or_seed 11 -min_access_points 3")
        # Only explicit command-line overrides can win over these assignments.
        for name in ("config.mk", "config2d.mk"):
            (case / name).write_text("".join(f"{key} := from_config\n" for key in self.options))
        (self.root / "Makefile").write_text(
            "include $(DESIGN_CONFIG)\n"
            ".PHONY: $(MAKECMDGOALS)\n"
            "$(MAKECMDGOALS):\n"
            "\t@echo '$@' >> calls\n"
            "\t@printf '%s\\n' " + " ".join(f"'$({key})'" for key in self.options) + " > $@.args\n")
        self.calls = self.root / "calls"

    def launch(self, target=None, ok=True, **options):
        self.calls.unlink(missing_ok=True)
        cmd = ["bash", STAGE if target else LAUNCHER, "demo_3D", "trial", "openroad", "gcd"]
        if target:
            cmd.append(target)
        result = subprocess.run(cmd, cwd=self.root, env=dict(PATH=os.environ["PATH"], **options),
                                capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, ok, result.stdout + result.stderr)
        return self.calls.read_text().splitlines() if self.calls.exists() else []

    def resolved(self, stage):
        return dict(zip(self.options, (self.root / f"{stage}.args").read_text().splitlines()))

    def test_full_flow_replaces_only_the_two_native_route_stages(self):
        native = self.launch()
        self.assertEqual(native[-4:], ["ord-cts-post", "ord-route-global", "ord-route-detail", "ord-final"])
        expected = native[:-3] + ["ord-route-f3dgr", "ord-final"]
        expected.insert(expected.index("clean_all"), "ord-check-f3dgr")
        self.assertEqual(self.launch(ROUTE_BACKEND="f3dgr"), expected)
        self.assertEqual(self.launch(**self.options), expected)
        self.assertEqual(self.resolved("ord-check-f3dgr"), self.options)
        self.assertEqual(self.resolved("ord-route-f3dgr"), self.options)

    def test_failed_preflight_preserves_existing_variant(self):
        with (self.root / "Makefile").open("a") as f:
            f.write("\t@test '$@' != ord-check-f3dgr\n")
        self.assertEqual(self.launch(ok=False, **self.options),
                         ["ord-check-placement", "ord-check-f3dgr"])

    def test_resume_uses_one_f3dgr_stage_then_the_matching_checker(self):
        self.assertEqual(self.launch(START_FROM="ord-route", **self.options),
                         ["ord-route-f3dgr", "ord-final"])
        self.assertEqual(self.resolved("ord-route-f3dgr"), self.options)
        final_keys = {"ROUTE_BACKEND", "OPENROAD_EXE", "F3DGR_CHECK_OPENROAD", "RCX_RULES"}
        self.assertEqual(self.resolved("ord-final"),
                         {k: v if k in final_keys else "from_config" for k, v in self.options.items()})
        self.assertEqual(self.launch(START_FROM="ord-route"),
                         ["ord-route-global", "ord-route-detail", "ord-final"])

    def test_stage_and_aggregate_targets_keep_overrides(self):
        for target in ("ord-route", "ord-route-3d-cts", "ord-3d-flow", "ord-route-f3dgr", "ord-f3dgr-guides"):
            with self.subTest(target=target):
                self.assertEqual(self.launch(target, **self.options), [target])
                self.assertEqual(self.resolved(target), self.options)

    def test_bad_backend_or_mode_fails_before_cleanup(self):
        self.assertEqual(self.launch(ok=False, ROUTE_BACKEND="f3dgr", F3DGR_MODE="fixed",
                                     F3DGR_REPAIR="1"), [])
        self.assertEqual(self.launch(ok=False, ROUTE_BACKEND="f3dgr", F3DGR_MODE="fixed",
                                     F3DGR_METAL_SHARING="1"), [])
        for bad in (dict(ROUTE_BACKEND="invalid"), dict(F3DGR_MODE="typo"), dict(F3DGR_INCREMENTAL="yes"),
                    dict(F3DGR_INCREMENTAL="1", F3DGR_REPAIR="0"), dict(F3DGR_DRT_MODE="typo"),
                    dict(F3DGR_REPAIR="yes"), dict(F3DGR_MODE="fixed"), dict(SKIP_GRT_REPAIR="1"),
                    dict(F3DGR_METAL_SHARING=""), dict(F3DGR_METAL_SHARING="yes"),
                    dict(F3DGR_MODE="fixed", F3DGR_REPAIR="0", F3DGR_METAL_SHARING="1"),
                    dict(F3DGR_MAX_DRC="1"), dict(NUM_CORES="33"), dict(START_FROM="ord-route-detail")):
            with self.subTest(bad=bad):
                self.assertEqual(self.launch(ok=False, **{**self.options, **bad}), [])

    def test_joint_can_disable_sharing_and_native_ignores_the_switch(self):
        options = dict(self.options, F3DGR_METAL_SHARING="0")
        self.launch(**options)
        self.assertEqual(self.resolved("ord-check-f3dgr"), options)
        self.assertEqual(self.resolved("ord-route-f3dgr"), options)
        self.assertEqual(self.launch(START_FROM="ord-route", F3DGR_METAL_SHARING="1"),
                         ["ord-route-global", "ord-route-detail", "ord-final"])

    def test_make_f3dgr_defaults_override_only_the_case_repair_policy(self):
        # The full flow uses target-private variables introduced in GNU Make 3.82.
        if "GNU Make 3.81" in subprocess.check_output(["make", "--version"], text=True):
            self.skipTest("The full flow needs GNU Make 3.82 or newer")
        # Resolve the real GCD design configuration, including SKIP_GRT_REPAIR=1.
        probe = ("ord-probe:\n\t@echo $$ROUTE_BACKEND $$F3DGR_MODE $$F3DGR_DRT_MODE "
                 "$$F3DGR_METAL_SHARING $$F3DGR_REPAIR $$F3DGR_INCREMENTAL $$SKIP_GRT_REPAIR\n")
        def resolved(*options, platform="nangate45_3D", **env):
            result = subprocess.run(
                ["make", "-s", "-f", "Makefile", "-f", "-", "ord-probe",
                 f"DESIGN_CONFIG=designs/{platform}/gcd/config.mk", *options],
                cwd=ROOT, input=probe, env=dict(PATH=os.environ["PATH"], **env),
                capture_output=True, text=True, check=True)
            return result.stdout.splitlines()[-1].split()

        native = resolved()
        self.assertEqual((native[0], native[-1]), ("native", "1"))
        backend = "ROUTE_BACKEND=f3dgr"
        joint = ["f3dgr", "joint", "stack", "1", "1", "0", "0"]
        self.assertEqual(resolved(ROUTE_BACKEND="f3dgr"), joint)
        self.assertEqual(resolved(backend, "F3DGR_MODE=joint"), joint)
        mixed = "asap7_nangate45_3D"
        self.assertEqual(resolved(backend, platform=mixed), ["f3dgr", "joint", "split", "1", "1", "0", "0"])
        self.assertEqual(resolved(backend, platform=mixed, F3DGR_DRT_MODE="stack"), joint)
        self.assertEqual(resolved(backend, platform="asap7_3D"), joint)
        self.assertEqual(resolved(backend, "F3DGR_MODE=fixed")[1:6], ["fixed", "split", "0", "0", "0"])
        self.assertEqual(resolved(backend, "F3DGR_METAL_SHARING=0", "F3DGR_DRT_MODE=split",
                                  "F3DGR_REPAIR=0")[1:6], ["joint", "split", "0", "0", "0"])
        self.assertEqual(resolved(backend, SKIP_GRT_REPAIR="1")[4:], ["0", "0", "1"])

    def test_make_native_openroad_and_lookup_defaults_preserve_overrides(self):
        keys = ("ROUTE_BACKEND", "F3DGR_MODE", "F3DGR_DRT_MODE", "F3DGR_REPAIR", "F3DGR_INCREMENTAL",
                "F3DGR_JOINT_OPENROAD", "F3DGR_STACK_OPENROAD", "OPENROAD_PYTHON_EXE", "F3DGR_EXE",
                "F3DGR_FLUTE_DIR")
        prefixes = tuple(f"export {key} " for key in (*keys, "ORFS_DIR")) + ("f3dgr_orfs_root =",)
        declarations = [line for line in (ROOT / "Makefile").read_text().splitlines()
                        if line.startswith(prefixes)]
        probe = "\n".join(declarations) + "\nprobe:\n\t@printf '%s\\n' " + " ".join(
            f'"$${key}"' for key in keys) + "\n"
        override = dict(F3DGR_JOINT_OPENROAD="/joint", F3DGR_STACK_OPENROAD="/stack",
                        OPENROAD_PYTHON_EXE="/adapter", F3DGR_EXE="/fixed", F3DGR_FLUTE_DIR="/my tables")
        for settings in ({}, {"ORFS_DIR": "relative tree"}, {"ORFS_DIR": "/absolute tree"}, override):
            with self.subTest(settings=settings):
                result = subprocess.run(["make", "-sf", "-", "probe", "OPENROAD_EXE=/native openroad",
                                         *(f"{k}={v}" for k, v in settings.items())], cwd=self.root,
                                        env=dict(PATH=os.environ["PATH"]), input=probe,
                                        capture_output=True, text=True, check=True)
                values = dict(zip(keys, result.stdout.splitlines()))
                self.assertEqual(values["ROUTE_BACKEND"], "native")
                for key in keys[5:8]:
                    self.assertEqual(values[key], settings.get(key, "/native openroad"))
                orfs = self.root / settings.get("ORFS_DIR", "../ORFS-Research")
                for key, path in (("F3DGR_EXE", "tools/install/OpenROAD/bin/pin3d_f3dgr"),
                                  ("F3DGR_FLUTE_DIR", "tools/OpenROAD/src/3dgr/etc")):
                    self.assertTrue(Path(values[key]).is_absolute())
                    self.assertEqual(Path(values[key]).resolve(), Path(settings.get(key, orfs / path)).resolve())


if __name__ == "__main__":
    unittest.main()
