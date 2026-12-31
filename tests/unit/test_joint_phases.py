"""ECO phase boundaries and retry policy without any OpenROAD processes."""
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2]/"scripts_3droute"))
from joint_phases import repair_steps, solve


class JointPhases(unittest.TestCase):
    def test_native_tier_order_and_switch_precedence(self):
        self.assertEqual(repair_steps({}), ["upper_design", "upper_timing", "bottom_design", "bottom_timing"])
        timing = ["upper_timing", "bottom_timing"]
        design = ["upper_design", "bottom_design"]
        self.assertEqual(repair_steps(dict(SKIP_GRT_REPAIR_SETUP="1", SKIP_GRT_REPAIR_DESIGN="1")), timing)
        self.assertEqual(repair_steps(dict(SKIP_GRT_REPAIR_HOLD="1", SKIP_GRT_REPAIR_SETUP="1")), design)
        self.assertEqual(repair_steps(dict(SKIP_GRT_REPAIR_TIMING="1", SKIP_GRT_REPAIR_HOLD="0")), design)
        self.assertEqual(repair_steps(dict(SKIP_INCREMENTAL_REPAIR="YES", SKIP_GRT_REPAIR="0")), repair_steps({}))
        for config in [dict(SKIP_GRT_REPAIR="1"), dict(SKIP_GRT_REPAIR_HOLD="yes"),
                       dict(SKIP_GRT_REPAIR_TIMING="1", SKIP_GRT_REPAIR_DESIGN="1"),
                       dict(SKIP_INCREMENTAL_REPAIR="on")]:
            with self.subTest(config=config), self.assertRaises(ValueError):
                repair_steps(config)

    def exercise(self, responses):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        here = Path(tmp.name)
        (here/"logs").mkdir()
        for name in ("adapter.json", "merged_design.json"):
            (here/name).write_text(name)
        self.run_meta = dict(steps=[])
        run = mock.Mock(work=here, metadata=self.run_meta)
        self.tried = []
        self.work = here
        answers = iter(responses)

        def engine(run, *args, repair_dir, repair_step, save_rc, previous=None, expand=()):
            self.assertTrue(save_rc)
            self.assertEqual(repair_step, "bottom_design")
            self.tried.append((previous, set(expand)))
            result = next(answers)
            if isinstance(result, Exception):
                raise result
            (here/"engine").mkdir()
            log = here/"logs/f3dgr-joint.log"
            with log.open("x") as f:
                f.write(str(len(self.tried)))
            run.metadata["steps"].append(dict(log=str(log)))
            repair_dir.mkdir()
            (repair_dir/"4_cts.def").write_text(str(len(self.tried)))
            return result

        with mock.patch("f3dgr_joint.route_joint", side_effect=engine):
            solve(run, "binary", "lut", 2, "current", "prior", "bottom_design", here/"repaired")

    def test_only_conflicting_neighbors_expand_and_candidates_are_kept(self):
        self.exercise([{"a","b"}, set()])
        self.assertEqual(self.tried,[("prior",set()), ("prior",{"a","b"})])
        self.assertEqual((self.work/"candidate-1/repaired/4_cts.def").read_text(), "1")
        self.assertEqual((self.work/"candidate-1/adapter.json").read_text(), "adapter.json")
        self.assertEqual((self.work/"repaired/4_cts.def").read_text(), "2")
        self.assertTrue(all(Path(s["log"]).is_file() for s in self.run_meta["steps"]))

    def test_persistent_new_overflow_releases_all_once(self):
        self.exercise([{"a"}, {"b"}, set()])
        self.assertEqual(self.tried, [("prior",set()), ("prior",{"a"}), (None,set())])
        self.assertEqual(self.run_meta["incremental"]["fallback"], "full_after_local_expansion")
        self.assertEqual(len(self.run_meta["route_attempts"]),2)
        self.assertEqual((self.work/"repaired/4_cts.def").read_text(), "3")

    def test_bad_rc_does_not_trigger_fallback(self):
        with self.assertRaisesRegex(ValueError,"bad RC"):
            self.exercise([ValueError("bad RC")])
        self.assertEqual(self.tried, [("prior",set())])
        self.assertFalse((self.work/"repaired").exists())
