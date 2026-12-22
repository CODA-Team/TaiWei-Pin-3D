"""Native PDNSim forward and adjoint fields for one legalized TaiWei grid.

Run inside openroad -python. Search policy and acceptance live in pdn_core.tcl.
Positions are DBU, powers W, voltages V and objective changes fractions of VDD.
"""
from collections import Counter, defaultdict
import csv
import math
import os
from pathlib import Path
from statistics import mean
from tempfile import TemporaryDirectory

import odb
import openroad

NETS = ("BOT_VDD", "BOT_VSS")


def table(path):
    with path.open() as f:
        for row in f:
            net, x, y, *rest = row.split()
            yield (net, int(x), int(y)), rest


def load_power(path):
    with path.open() as f:
        return {n: (float(w), tier, int(macro))
                for n, w, tier, macro in csv.reader(f, delimiter="\t")}


def voltage(path, vdd, power):
    # A macro can have several ITerms. PDNSim shares current equally among
    # them. Use their mean for differentiating, worst terminal for acceptance.
    values = defaultdict(list)
    with path.open() as f:
        next(f)
        for row in f:
            name, _, _, _, _, v = row.rstrip().rsplit(",", 5)
            if name in power:
                values[name].append(vdd - float(v) if vdd else float(v))
    if values.keys() != power.keys():
        raise ValueError(f"Missing power terminals: {list(power.keys()-values.keys())[:4]}")
    return {n: (sum(v)/len(v), max(v)) for n, v in values.items()}


def edges(path, faces, dbu, name, sites, vertical_bottom):
    # PDNSim may merge a cut into different neighbors on its two faces.
    # EM identifies the actual endpoints. Its absolute current is not used
    # for the derivative, which requires signed potential differences.
    pairs = {}
    with path.open() as f:
        for line in f:
            if not line.startswith(faces):
                continue
            a, x, y, b, u, v, _ = line.split(",")
            if {a, b} != set(faces):
                continue
            x, y, u, v = (round(float(t)*dbu) for t in (x, y, u, v))
            first, second = (x, y), (u, v)
            if b == faces[0]:
                first, second = second, first
            # Merged nodes may move along their stripes by several pitches.
            # Intersect the two centerlines instead of averaging node positions.
            xx, yy = (first[0], second[1]) if vertical_bottom else (second[0], first[1])
            site = (name, xx, yy)
            if site not in sites:
                # A clipped stripe at the die boundary shifts the center of
                # the overlap. Require a one-to-one match to the real bonds.
                site = min(sites, key=lambda p: (p[1]-xx)**2 + (p[2]-yy)**2)
            if site in pairs:
                raise ValueError(f"Ambiguous merged HBT at {site}")
            pairs[site] = first, second
    if pairs.keys() != sites:
        raise ValueError(f"Expected {len(sites)} HBTs, mapped {len(pairs)}")
    return pairs


class Grid:
    def __init__(self, db, snapshot, out):
        # The generating Tcl profile owns the stack, tile size and TSV R.
        r, self.landing, self.feed, bottom, top, tile = os.environ["PDN_MODEL"].split()
        self.r, self.tile = float(r), float(tile)
        self.faces = bottom, top
        self.vdd = float(os.environ["PWR_NETS_VOLTAGES"].strip('"').split()[1])
        self.tech = openroad.Tech()
        self.design = openroad.Design(self.tech)
        # The ODB retains the platform sheet/cut resistances. Do not load
        # Liberty here: PDNSim adds user power to any STA-computed currents.
        self.design.readDb(str(db))
        self.psm = self.design.getPDNSim()
        self.block = self.design.getBlock()
        self.dbu = self.tech.getTech().getDbUnitsPerMicron()
        directions = tuple(self.tech.getTech().findLayer(l).getDirection() for l in self.faces)
        if set(directions) != {"HORIZONTAL", "VERTICAL"}:
            raise ValueError(f"HBTs require orthogonal stripes on {self.faces}")
        self.vertical_bottom = directions[0] == "VERTICAL"
        self.power = load_power(snapshot/"power.tsv")
        self.pressure = {p: float(a[0]) for p, a in table(snapshot/"pressure")}
        self.taps = {}
        self.hbts = {}
        self.source_nodes = {}
        self.branches = {}
        self.pins = {}
        self.targets = {}
        self.command(f"set_pdnsim_source_settings -external_resistance {self.r}")
        for name in NETS:
            net = self.block.findNet(name)
            if len(net.getBTerms()):
                raise ValueError(f"{name} has non-TSV sources")
            self.command(f"set_pdnsim_net_voltage -net {name} -voltage {self.vdd if name == NETS[0] else 0}")
            for sw in net.getSWires():
                for wire in sw.getWires():
                    if not wire.isVia():
                        continue
                    via = wire.getTechVia()
                    if via and via.getName() == "hb_layer_0":
                        self.hbts[name, *wire.getViaXY()] = wire
        if (out/"keep.sites").exists():
            keep = {site for site, _ in table(out/"keep.sites")}
            if not keep <= self.hbts.keys():
                raise ValueError("HBT subset does not match the legalized grid")
            for site in self.hbts.keys()-keep:
                odb.dbSBox_destroy(self.hbts.pop(site))
        for inst in self.block.getInsts():
            name = inst.getName()
            if name in self.power:
                self.psm.setInstPower(inst, None, self.power[name][0])
                continue
            if not inst.getMaster().getName().startswith("PIN3D_TSV_"):
                raise ValueError(f"No power for {name}")
            pin, = inst.getITerms()
            layer, box = pin.getGeometries()[0]
            net = pin.getNet()
            rail = net.getName()
            if layer.getName() != self.landing or len(pin.getGeometries()) != 1 or rail not in NETS:
                raise ValueError(f"Expected a single landing on {name}")
            # The insertion routine can align Y to clear a nearby row.
            # Match the requested site, but source the actual pin.
            _, nx, ny, _ = name.rsplit("_", 3)
            site = (rail, int(nx), int(ny))
            _, x, y = pin.getAvgXY()
            if site not in self.pressure or x != site[1]:
                raise ValueError(f"Unmapped TSV {name}")
            term = odb.dbBTerm_create(net, "pg_src_"+name)
            term.setSigType(net.getSigType())
            term.setIoType("INPUT")
            port = odb.dbBPin_create(term)
            port.setPlacementStatus("FIRM")
            # One narrow cross section of the horizontal landing. A whole
            # landing can create multiple external resistors in parallel.
            odb.dbBox_create(port, layer, x-1, box.yMin(), x+1, box.yMax())
            self.taps[site] = (x, box.yMin(), box.yMax())
            self.psm.setInstPower(inst, None, 0.)
        if len(self.power)+len(self.taps) != len(self.block.getInsts()):
            raise ValueError("STA and legalized instances differ")
        self.rh = self.tech.getTech().findLayer("hb_layer").getResistance()

    def command(self, cmd):
        result = self.design.evalTclString("if {[catch {"+cmd+"} msg]} {set msg} else {set msg {}}")
        if result:
            raise RuntimeError(f"{cmd}: {result}")

    def solve(self, name, tmp, adjoint=False):
        print("PDNSim", name, "adjoint" if adjoint else "forward", flush=True)
        net = self.block.findNet(name)
        vf, em = tmp/"voltage.csv", tmp/"em.csv"
        args = "" if adjoint else f" -voltage_file {{{vf}}} -enable_em -em_outfile {{{em}}}"
        self.command(f"analyze_power_grid -net {name}"+args)
        fields = {}
        for layer in dict.fromkeys((self.landing, self.feed, *self.faces)):
            ir = self.psm.getIRDropForLayer(net, self.tech.getTech().findLayer(layer))
            fields[layer] = {(pt.x(), pt.y()): v for pt, v in ir.items()}
        if not adjoint:
            self.pins[name] = voltage(vf, self.vdd if name == NETS[0] else 0, self.power)
            self.branches.update(edges(em, self.faces, self.dbu, name,
                                       {p for p in self.hbts if p[0] == name}, self.vertical_bottom))
        landing = fields[self.landing]
        total = 0.
        for site, (x, lo, hi) in self.taps.items():
            if site[0] == name:
                matches = [p for p in landing if abs(p[0]-x) <= 1 and lo <= p[1] <= hi]
                if len(matches) != 1:
                    raise ValueError(f"{site} maps to {len(matches)} source nodes")
                self.source_nodes[site] = matches[0]
                total += landing[matches[0]]/self.r
        expected = sum(w for w, _, _ in self.power.values())/self.vdd
        if adjoint:
            expected += self.extra
        if not math.isclose(total, expected, rel_tol=2e-4):
            raise ValueError(f"{name} source current {total} vs {expected} A")
        print(f"{name} sum I={total:.9f} A, expected={expected:.9f} A", flush=True)
        return fields

    def evaluate(self, out, rank):
        with TemporaryDirectory(dir=out) as tmp:
            fwd = {}
            for name in NETS:
                self.psm.clearSolvers()
                fwd[name] = self.solve(name, Path(tmp))
            dd, ss = (self.pins[n] for n in NETS)
            drop = {n: (dd[n][0]+ss[n][0])/self.vdd for n in self.power}
            peak = {n: (dd[n][1]+ss[n][1])/self.vdd for n in self.power}
            worst = max(peak, key=peak.get)
            if not all(math.isfinite(v) and v >= 0 for v in peak.values()) or max(drop.values()) <= 0:
                raise ValueError("Invalid IR solution")
            # L12 highlights the most affected loads while retaining a smooth gradient.
            norm = mean(v**12 for v in drop.values())**(1/12)
            with (out/"loads.tsv").open("w") as f:
                print("instance\ttier\tmacro\tpower_W\tVDD_loss_V\tVSS_rise_V\tdrop", file=f)
                for n, (w, tier, macro) in self.power.items():
                    print(n, tier, macro, w, dd[n][1], ss[n][1], peak[n], sep="\t", file=f)
            if rank:
                # With STA disabled in this private copy, replace each injected
                # power by P + eps*VDD*dJ/d(loss), where loss is in volts.
                eps = 0.001
                self.extra = 0.
                for n, d in drop.items():
                    delta = eps*(d/norm)**11/len(drop)
                    if delta > 0:
                        self.psm.setInstPower(self.block.findInst(n), None, self.power[n][0]+delta)
                        self.extra += delta/self.vdd
                with (out/"slopes").open("w") as f:
                    for name in reversed(NETS):
                        if name == NETS[0]:
                            self.psm.clearSolvers()
                        trial = self.solve(name, Path(tmp), True)
                        self.derivatives(f, name, fwd[name], trial, eps)
        with (out/"metrics").open("w") as f:
            print(peak[worst], norm, len(self.taps), len(self.hbts),
                  sum(w for w, _, _ in self.power.values()),
                  sum(w for w, _, m in self.power.values() if m),
                  *(max(v for n, v in peak.items() if self.power[n][1] == t)
                    for t in ("bottom", "upper")), file=f)

    def derivatives(self, f, name, u, perturbed, eps):
        # For a branch a-b, -dJ/dg = (u_a-u_b)*(lambda_a-lambda_b).
        # Return the signed contribution of its conductance, in supply fractions.
        def emit(action, site, resistance, drop, other, pressure):
            impact = drop*(other-drop)/(eps*resistance)
            print(action, *site, impact, pressure, file=f)
        for site, point in self.source_nodes.items():
            if site[0] == name:
                emit("remove", site, self.r, u[self.landing][point],
                     perturbed[self.landing][point], self.pressure[site])
        # New taps have no landing yet. Probe the nearest node on the same
        # feed. This is a ranking approximation, never an acceptance test.
        cols = defaultdict(list)
        for point in u[self.feed]:
            cols[point[0]].append(point)
        for site, risk in self.pressure.items():
            if site[0] != name or site in self.taps:
                continue
            _, x, y = site
            col = min(cols, key=lambda k: abs(k-x))
            if abs(col-x) > 2*self.dbu:
                continue
            point = min(cols[col], key=lambda p: abs(p[1]-y))
            emit("add", site, self.r, u[self.feed][point], perturbed[self.feed][point], risk)
        low, high = self.faces
        for site, (a, b) in self.branches.items():
            if site[0] == name:
                emit("hbt", site, self.rh, u[low][a]-u[high][b],
                     perturbed[low][a]-perturbed[high][b], self.demand[site])

    def signal_pressure(self, snapshot):
        # Count signal crossings near each power bond in the FastRoute guides.
        # A die transition seen twice at one site on one net counts once.
        pitch = round(self.dbu*self.tile)
        def tile(x, y):
            return int(x)//pitch, int(y)//pitch
        counts = Counter()
        points = set()
        with (snapshot/"routes.seg").open() as f:
            for line in f:
                row = line.split()
                if len(row) == 6 and (row[2], row[5]) in (self.faces, self.faces[::-1]):
                    points.add(tile(row[0], row[1]))
                elif row == [")"]:
                    counts.update(points)
                    points.clear()
        self.demand = {s: math.log1p(counts[tile(*s[1:])]) for s in self.hbts}


if __name__ == "__main__":
    out = Path(os.environ["OBJECTS_DIR"])
    snapshot = Path(os.environ["PDN_SNAPSHOT"])
    grid = Grid(Path(os.environ["RESULTS_DIR"])/"3_legalize.odb", snapshot, out)
    rank = os.environ["PDN_RANK"] == "1"
    if rank:
        grid.signal_pressure(snapshot)
    grid.evaluate(out, rank)
