"""Translate a sparse joint ECO to and from the engine's dense local numbering.

The solver sees the full STA graph, but owns only the active parents.  No
numeric instance, pin, route or HBT ID is assumed to survive an ECO.
"""
from io import StringIO
import json

from contract import require


def input_keys(plan):
    """Recover the original *pre-borrow* names, before the 1 -> 3 split."""
    index = 0
    for parent in plan["parents"]:
        names = ["n" + str(index)]
        if parent["cross_die"]:
            names.append("n" + str(index + 1))
        yield parent, names
        index += len(names)


class Reuse:
    def __init__(self, delta, plan, tile, origin):
        self.delta = delta
        self.frozen = {}
        self.active_keys = set()
        self.alias = {}
        self.movable = {}
        self.frozen_routes = {}
        self.frozen_points = {}
        self.fixed_portals = {}
        self.groups = []
        self.reserved = {tuple(p) for p in delta.reserved}
        self.tile, self.origin = tile, origin
        self.cells = {self.cell(p) for p in self.reserved}
        require(len(self.cells) == len(self.reserved), "Repeated retained borrowing portal")
        self.row_by_parent = {r["parent"]: r for r in delta.sharing}
        previous = {p["name"]: (p, keys) for p, keys in input_keys(delta.previous)}
        terms = {t["id"]: t for t in delta.previous["terminals"]}
        self.positions = {t["name"]: tuple(t["position"]) for t in plan["terminals"]}
        for p, keys in input_keys(plan):
            name = p["name"]
            reroute = name in delta.active
            if p["cross_die"]:
                tid, = {i for sub in p["subnets"] for i, k in sub["pins"] if k == -1}
                terminal = plan["terminals"][tid]
                if reroute:
                    alias = f"T{len(self.movable)}"
                    self.movable[alias] = terminal["name"]
                else:
                    alias = f"R{tid}"
                self.alias[terminal["name"]] = alias
            if reroute:
                self.active_keys.update(keys)
                continue
            old, old_keys = previous[name]
            self.frozen[name] = old
            require(old["cross_die"] == p["cross_die"], "Retained parent changed tiers")
            if len(old["subnets"]) == 3:
                old_keys = [f"{old_keys[0]}_{i}" for i in range(3)]
                keys = [f"{keys[0]}_{i}" for i in range(3)]
                self._keep_borrow(p, old, keys[0][:-2], terms)
            require(len(keys) == len(old_keys) == len(old["subnets"]), "Retained subnet mismatch")
            for key, prev, sub in zip(keys, old_keys, old["subnets"]):
                self.frozen_routes[key] = delta.routes[prev]
                if "local_point" in sub:
                    self.frozen_points[key] = tuple(sub["local_point"])
        require({pt for pair in self.fixed_portals.values() for pt in pair} == self.reserved,
                "Retained sharing sites do not match reservations")
        require(len(self.frozen) + len(delta.active) == len(plan["parents"]),
                "Incomplete incremental partition")

    def cell(self, xy):
        return tuple((x - o) // self.tile for x, o in zip(xy, self.origin))

    def _keep_borrow(self, parent, old, key, terms):
        """Pin membership and absolute coordinates both come from the old tree."""
        record = self.row_by_parent[parent["name"]]
        positions = [tuple(terms[t]["position"]) for t in record["terminals"]]
        cells = [self.cell(xy) for xy in positions]
        require(len(cells) == 2 and cells == list(map(tuple, record["cells"])),
                "Stale checkpoint borrowing GCells")
        self.fixed_portals[key] = positions
        pins = {tuple(pin): i for i, pin in enumerate(parent["subnets"][0]["pins"])}
        self.groups.append(" ".join([key, *[str(v) for c in cells for v in c]]))
        for role in (0, 2):
            members = [pins[tuple(self.delta.pin_map[tuple(pin)])]
                       for pin in old["subnets"][role]["pins"] if pin[1] != -1]
            self.groups.append(" ".join(map(str, [len(members), *members])))

    def masks(self, sites):
        active_sites = [self.positions[name] for name in self.movable.values()]
        blocked = set(self.positions.values()) - set(active_sites)
        # Only the physical site is occupied for mandatory crossings.
        # Optional crossings also respect a separate one-per-GCell mask.
        blocked.update(self.reserved)
        blocked.update((s["x"],s["y"]) for s in sites if s["blocked"])
        require(blocked.isdisjoint(active_sites), "Active seed collided with a fixed site")
        return sorted(blocked), active_sites

    def capacity(self, caps, level, ny):
        for idx, cap in enumerate(caps):
            used = self.delta.demand.get((level, idx//ny, idx%ny), 0)
            yield max(0, cap-used)

    def configure(self, engine, previous, env):
        active = engine / "active.txt"
        active.write_text("".join(k+"\n" for k in sorted(self.active_keys)))
        portals = engine / "retained_portals.txt"
        portals.write_text("".join(f"{x} {y}\n" for x,y in sorted(self.cells)))
        env.update(PIN3D_JOINT_RETAINED_PORTALS=str(portals),
                   PIN3D_JOINT_RC_IN=str(previous/"engine/joint.rc"),
                   PIN3D_JOINT_ACTIVE=str(active))
        info = dict(self.delta.stats, active_parents=sorted(self.delta.active),
                    retained_parents=len(self.frozen), active_subnets=len(self.active_keys),
                    active_hbts=len(self.movable), aliases=self.alias,
                    retained_borrow_sites=self.fixed_portals)
        (engine/"incremental.json").write_text(json.dumps(info, sort_keys=True)+"\n")
        return info

    def sharing_stream(self, stream):
        header = stream.readline().split()
        require(len(header) == 2 and header[0] == "PIN3D_SHARING_V1",
                "Missing active sharing header")
        count = int(header[1])
        require(0 <= count <= len(self.active_keys), "Invalid active sharing count")
        rows = [f"PIN3D_SHARING_V1 {count+len(self.fixed_portals)}", *self.groups]
        for _ in range(count):
            record = stream.readline().split()
            require(len(record) == 5 and record[0] in self.active_keys, "Foreign active borrowing net")
            rows.extend([" ".join(record), stream.readline().strip(), stream.readline().strip()])
        return StringIO("\n".join(rows)+"\n")

    def merge_routes(self, stream, out, nets):
        """Keep the actual partial output intact and write a complete route file."""
        expected = set(nets) - self.frozen_routes.keys()
        require(self.frozen_routes.keys() <= nets.keys() and
                stream.readline().split() == ["PIN3D_ROUTES_V1", str(len(expected))],
                "Incorrect active route count")
        print("PIN3D_ROUTES_V1", len(nets), file=out)
        for name, segments in self.frozen_routes.items():
            print(name, len(segments), file=out)
            for segment in segments:
                print(*segment, file=out)
        while expected:
            key, count = stream.readline().split()
            require(key in expected and int(count) >= 0, "Missing, frozen or repeated active subnet")
            expected.remove(key)
            print(key, count, file=out)
            for _ in range(int(count)):
                line = stream.readline()
                require(len(line.split()) == 6, "Truncated incremental segment")
                out.write(line)
        require(not stream.read().strip(), "Trailing active routes")

    def verify(self, plan):
        for p in plan["parents"]:
            old = self.frozen.get(p["name"])
            if old is None:
                continue
            require([(s["die"], s["guides"]) for s in p["subnets"]] ==
                    [(s["die"], s["guides"]) for s in old["subnets"]],
                    f"Retained guides changed on {p['name']}")
            def coords(net, records):
                return sorted((sub["die"], tuple(records[i]["position"]))
                              for sub in net["subnets"] for i, k in sub["pins"] if k == -1)
            require(coords(p, plan["terminals"]) == coords(old, self.delta.previous["terminals"]),
                    f"Retained HBT moved on {p['name']}")
