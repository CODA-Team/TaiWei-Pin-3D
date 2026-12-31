"""Independent audit of exported joint problems, solutions, logs and plans."""
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts_3droute/f3dgr_engine/tests"))
from check_joint_run import audit


class SharingRun(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.engine = self.root / "engine"
        self.engine.mkdir()
        (self.root / "logs").mkdir()
        self.log = self.root / "logs/f3dgr-joint.log"
        self.out = self.engine / "joint.out"
        # Four lattice points per GCell. In (0,0) the first is blocked, the
        # second becomes mandatory after the move, and the third is freed.
        layers = "".join(f"M{i} {(i-1)%2} 1 1 0 1\n0\n" + "0 " * 12 + "\n"
                         for i in range(1, 6))
        (self.engine / "joint.problem").write_text(
            "PIN3D_JOINT_V1 1000 -40 60 10 4 3 5 3 3\n-39 61 5 5 8 6 1 1\n"
            "0 0\n1 0\n10 10 10\n10 10\n" + layers +
            'n0 "mixed" 0 1 2\nI "a" "Z" 1 1 2 0 0\nH "T0" "" 0 1 2 0 0\n'
            'n1 "mixed" 1 1 2\nI "b" "A" 0 1 3 0 0\nH "T0" "" 1 1 3 0 0\n'
            'n2 "local" 1 0 2\nI "c" "Z" 1 1 3 0 0\nI "d" "A" 0 1 3 2 0\n')

    def write_run(self, enabled=True, borrowed=True):
        added = 2 if borrowed else 0
        groups = [f"[grouped-layer] group={i} die={i//2} direction={d} level=0 members=1 r=1 c=2"
                  for i, d in enumerate("VHVH")]
        metals = [f"M{i}=(r=1,c=2,die={int(i>3)},via_r=3,via_c=4)" for i in range(1, 6)]
        self.log.write_text("\n".join([
            "PIN3D_JOINT_INPUT dies=2 layers=5 bottom=3 nets=3 bonds=1 constrained=1 hbt_ohm=3 hbt_ff=4",
            *groups, "[pin3d-group-via] lower=0 upper=1 r=3 c=4",
            "[pin3d-group-via] lower=2 upper=3 r=3 c=4",
            "[grouped-hbt-hop] landing=1 bond_r=3 bond_c=4",
            "[timing-owner] rc_layers " + " ".join(metals),
            "[pin3d-final-rc] physical=1 trees=3 failed=0 parents=2",
            "PIN3D_JOINT_FINAL_RC parents=2 expected=2",
            f"[pin3d-hbt] mandatory=1 moved=1 added={added} sharing={'on' if enabled else 'off'}",
            f"PIN3D_JOINT_COMPLETE callbacks=2 moves=1 sharing={int(enabled)}"
            + (f" added={added}" if enabled else "")]))
        self.out.write_text("PIN3D_JOINT_ROUTES_V1 1 2\nT0 -34 61 -39 66\n"
            + (f"PIN3D_SHARING_V1 {int(borrowed)}\n" if enabled else "")
            + ("n2 0 0 2 0\n1 0\n1 1\n" if borrowed else "")
            + f"PIN3D_ROUTES_V1 {3+added}\nn0 0\nn1 0\n"
            + ("n2_0 0\nn2_1 1\n2 0 0 2 2 0\nn2_2 0\n" if borrowed else "n2 1\n3 0 0 3 2 0\n"))
        mixed = [dict(die=i, pins=[[i, 0], [0, -1]]) for i in (0, 1)]
        local = [dict(die=1, pins=[[2, 0], [1, -1]]), dict(die=0, pins=[[1, -1], [2, -1]]),
                 dict(die=1, pins=[[3, 0], [2, -1]])] if borrowed else [dict(die=1, pins=[[2, 0], [3, 0]])]
        xy = [[-39, 66], [-34, 61], [-19, 61]][:1+added]
        plan = dict(metal_sharing=enabled, terminals=[dict(id=i, position=p) for i,p in enumerate(xy)],
                    parents=[dict(name="mixed", subnets=mixed), dict(name="local", subnets=local)])
        stats = dict(metal_sharing=enabled, hbt_count=1+added, subnets=3+added)
        if enabled:
            stats.update(mandatory_hbts=1, added_hbts=added, sharing_nets=int(borrowed))
        (self.engine / "route_plan.json").write_text(json.dumps(plan))
        (self.engine / "f3dgr_summary.json").write_text(json.dumps(stats))

    def test_enabled_borrowed_and_legacy_off(self):
        for enabled, borrowed in ((True, True), (True, False), (False, False)):
            with self.subTest(enabled=enabled, borrowed=borrowed), redirect_stdout(StringIO()):
                self.write_run(enabled, borrowed)
                audit(self.root)

    def test_reject_invalid_sharing(self):
        plan, stats = self.engine / "route_plan.json", self.engine / "f3dgr_summary.json"
        for path, old, new, reason in (
                (self.log, "sharing=1 added=2", "sharing=0 added=2", "inconsistent sharing"),
                (self.log, "trees=3", "trees=5", "parent RC"),
                (self.out, "SHARING_V1 1", "SHARING_V1 0", "sharing header"),
                (self.out, "n2 0 0 2 0", "n0 0 0 2 0", "same-die"),
                (self.out, "n2 0 0 2 0", "n2 0 0 0 0", "reused"),
                (self.out, "1 0\n1 1", "1 0\n1 0", "duplicated terminals"),
                (self.out, "1 0\n1 1", "1 1\n1 0", "driver"),
                (self.out, "2 0 0 2 2 0", "2 0 0 3 2 0", "escaped"),
                (self.out, "n2_2 0", "n2_1 0", "repeated routed"),
                (stats, '"added_hbts": 2', '"added_hbts": 0', "statistics"),
                (plan, "[-34, 61]", "[-39, 66]", "collision"),
                (plan, "[-34, 61]", "[-34, 66]", "borrowed HBT topology"),
                (plan, "[[1, -1], [2, -1]]", "[[1, -1], [2, -1], [3, 0]]", "borrowed HBT topology"),
                (plan, '"local"', '"mixed"', "wrong HBT parent")):
            with self.subTest(change=new):
                self.write_run()
                self.assertIn(old, path.read_text())
                path.write_text(path.read_text().replace(old, new))
                with self.assertRaisesRegex(ValueError, reason):
                    audit(self.root)


if __name__ == "__main__":
    unittest.main()
