"""Read-back tests for incremental GR across changes in local ID assignment."""
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import struct
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts_3droute/f3dgr_engine/tests"))
from check_incremental_run import audit_stage


def tree(name, a, b, ohm=10):
    def text(s):
        return struct.pack("=I", len(s)) + s.encode()
    return (text(name) + struct.pack("=Id", 2, 1) + text("I1:"+a+"Z")
            + struct.pack("=d", 2) + text("I1:"+b+"A") + struct.pack("=IId", 0, 1, ohm))


class IncrementalAudit(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.engine = self.root/"engine"
        self.engine.mkdir()
        (self.root/"logs").mkdir()
        self.stdout = redirect_stdout(StringIO())
        self.stdout.__enter__()
        self.addCleanup(self.stdout.__exit__, None, None, None)

    def stage(self, previous=None, noop=False, corrupt=""):
        e = self.engine
        inc = previous is not None
        mixed = dict(name="cross", cross_die=True, subnets=[
            dict(die=k, pins=[[k,0],[0,-1]], guides=[9 if corrupt == "guide" else 1])
            for k in (0,1)])
        local = dict(name="local", cross_die=False, subnets=[dict(die=1, pins=[[2,0],[3,0]], guides=[])])
        xy = [1,0] if corrupt == "HBT" else [0,0]
        plan = dict(parents=[local,mixed] if inc else [mixed,local], metal_sharing=True,
                    terminals=[dict(name="T0",id=0,position=xy)])
        (e/"route_plan.json").write_text(json.dumps(plan))
        (e/"hbt_sharing.json").write_text("[]")
        (e/"f3dgr_summary.json").write_text(json.dumps(dict(metal_sharing=True,hbt_count=1,
            sharing_nets=0,added_hbts=0,mandatory_hbts=1,subnets=3)))
        refs = {f"{k}:0": dict(kind="iterm", inst=c, driver=k%2==0, pin="AZ"[k%2==0])
                for k,c in enumerate("abcd")}
        (self.root/"adapter.json").write_text(json.dumps(dict(pins=refs)))
        alias = "R0" if inc else "T0"
        active = int(not noop) if inc else 2
        if inc:
            (e/"active.txt").write_text("n0\n" if active else "")
            (e/"retained_portals.txt").write_text("0 0\n" if corrupt == "portal" else "")
            (e/"incremental.json").write_text(json.dumps(dict(aliases={"T0":alias},
                active_parents=["local"] if active else [], retained_parents=2-active,
                active_subnets=active,active_hbts=0)))
        first = int(inc)
        a,b,c = f"n{first}",f"n{first+1}","n0" if inc else "n2"
        rows = [f'{a} "cross" 0 1 2\nI "a" "Z" 1 1 2 0 0\nH "{alias}" "" 0 1 2 0 0\n',
                f'{b} "cross" 1 1 2\nI "b" "A" 0 1 3 0 0\nH "{alias}" "" 1 1 3 0 0\n']
        rows.insert(0 if inc else 2, f'{c} "local" 1 0 2\nI "c" "Z" 1 1 3 0 0\nI "d" "A" 0 1 3 1 0\n')
        (e/"joint.problem").write_text("PIN3D_JOINT_V1 1000 0 0 1 4 4 5 3 3\n"
            f"0 0 1 1 4 4 {int(inc)} {int(not inc)}\n{xy[0]} 0\n"+"\n"*17+"".join(rows))
        new = int(corrupt in {"active","retained"})+1
        frozen = f"{a} 1\n2 0 0 2 0 {new if corrupt=='retained' else 1}\n{b} 0\n"
        routed = f"{c} 1\n3 0 0 3 1 0\n"
        (e/"joint.routes").write_text("PIN3D_ROUTES_V1 3\n"+frozen+routed)
        raw = "" if noop else ("" if inc else frozen)+routed.replace("3 1 0",f"3 {new} 0" if corrupt=="active" else "3 1 0")
        n = active if inc else 3
        (e/"joint.out").write_text("PIN3D_JOINT_ROUTES_V1 0 1\nPIN3D_SHARING_V1 0\n"
                                    f"PIN3D_ROUTES_V1 {n}\n"+raw)
        trees = [tree("cross","a","b",20 if corrupt=="RC" else 10),tree("local","c","d")]
        (e/"joint.rc").write_bytes(struct.pack("=QI",0x50494E3344524301,2)
                                   + b"".join(reversed(trees) if inc else trees))
        (self.root/"logs/f3dgr-joint.log").write_text(
            (f"PIN3D_JOINT_RETAINED boxes={3-n} portals=0\n" if inc else "")
            + f"PIN3D_JOINT_RC_REPLAY retained={2-active} active={active} total=2\n"
            "PIN3D_JOINT_FINAL_RC parents=2 expected=2\n"
            "PIN3D_JOINT_COMPLETE callbacks=1 moves=0 sharing=1 added=0\n"
            + (f"[pin3d-final-rc] physical=1 trees={n} failed=0 parents={active}\n" if active else ""))
        return audit_stage(self.root, previous)

    def test_reindexed_and_empty_active_set(self):
        first = self.stage()
        self.assertEqual(self.stage(first), first)
        self.assertEqual(self.stage(first, noop=True), first)

    def test_reject_changed_retained_data_and_unmerged_active_result(self):
        first = self.stage()
        for key in ("guide","HBT","RC","retained","active","portal"):
            with self.subTest(corrupt=key), self.assertRaisesRegex(ValueError, "retained|active segments"):
                self.stage(first, corrupt=key)


if __name__ == "__main__":
    unittest.main()
