"""Joint two-tier F3DGR with a live OpenSTA graph and mandatory passive HBTs."""
from collections import defaultdict
import json
import os
from pathlib import Path
import shutil

from contract import require, tcl_word, validate_plan
from f3dgr import access_points, capacities, centers, layer_map, read_routes
from f3dgr_bonding import make_plan
from f3dgr_sharing import commit_sharing
from odb_adapter import die_grid_profile, drt_grid_pitch, read_json

HERE = Path(__file__).resolve().parent


def lattice(sites):
    axes = []
    for key in ("x", "y"):
        coords = sorted({s[key] for s in sites})
        steps = {b - a for a, b in zip(coords, coords[1:])}
        require(len(steps) == 1, f"Joint HBT grid requires uniform {key} tracks, at least two")
        axes.append((coords[0], steps.pop(), len(coords)))
    (ox, dx, nx), (oy, dy, ny) = axes
    require(len(sites) == nx * ny == len({(s["x"], s["y"]) for s in sites}),
            "Incomplete HBT lattice. Keep masked sites in the export")
    return ox, oy, dx, dy, nx, ny


def layout(merged, profile):
    # The shared GR grid is a search discretization, not an HBT site pitch.
    # DRT receives outward-snapped guides on its original, die-specific grid.
    tile = min(drt_grid_pitch(merged, die_grid_profile(profile, d)) for d in (0, 1))
    xl, xh, yl, yh = merged["die_region"]
    edges = [list(range(a, b, tile)) + [b] for a, b in ((xl, xh), (yl, yh))]
    require(min(map(len, edges)) >= 3, "Too few GCells for joint routing")
    bot = layer_map(merged, profile, 0)
    top = layer_map(merged, profile, 1)
    # M1_m is access-only. The materializer adds its physical pin rectangles
    # together with M2_m; the GR graph ends at M2_m. M1 is native access-only.
    return tile, edges, bot + list(reversed(top[1:])), len(bot)


def pin_info(merged, meta, sub, terms, layers, edges, bottom):
    die = sub["die"]
    active = layer_map(merged, meta["profile"], die)
    for pin in sub["pins"]:
        aps = access_points(merged, active, edges, terms, pin)
        mapped = []
        for level, x, y in aps:
            index = len(layers) - 1 - max(0, level - 1) if die else level
            require(0 <= index < len(layers) and (index >= bottom) == bool(die),
                    f"Invalid joint AP level on {sub['name']}")
            mapped.append((index, x, y))
        i, k = pin
        if k == -1:
            yield "H", terms[i]["name"], "", False, mapped
        else:
            ref = meta["pins"][f"{i}:{k}"]
            if ref["kind"] == "iterm":
                yield "I", ref["inst"], ref["pin"], ref["driver"], mapped
            else:
                yield "B", "", ref["name"], ref["driver"], mapped


def quote(value):
    require(not any(ord(c) < 32 for c in value), "Control character in design identifier")
    return json.dumps(value, ensure_ascii=False)


def write_joint(path, merged, meta, plan, reuse=None):
    tile, edges, layers, bottom = layout(merged, meta["profile"])
    nx, ny = (len(e)-1 for e in edges)
    x0, y0, dx, dy, count_x, count_y = lattice(meta["sites"])
    blocked = [(s["x"], s["y"]) for s in meta["sites"] if s["blocked"]]
    terms = {t["id"]: t for t in plan["terminals"]}
    seeds = [terms[t]["position"] for t in range(len(terms))]
    if reuse:
        blocked, seeds = reuse.masks(meta["sites"])
    obs = defaultdict(list)
    for o in merged["obstacles"]:
        obs[o["layer"]].append(o["bounds"])
    nets = {}
    dbu = merged["dbu"]
    with path.open("x") as f:
        print("PIN3D_JOINT_V1", dbu, edges[0][0], edges[1][0], tile, nx, ny, len(layers), bottom,
              sum(len(p["subnets"]) for p in plan["parents"]), file=f)
        print(x0, y0, dx, dy, count_x, count_y, len(blocked), len(seeds), file=f)
        for x, y in blocked + seeds:
            print((x-x0)//dx, (y-y0)//dy, file=f)
        for axis in edges:
            c = centers(axis)
            print(*(b-a for a, b in zip(c, c[1:])), file=f)
        for level, i in enumerate(layers):
            layer = merged["layers"][i]
            tracks = layer.get("track_coordinates") or range(
                layer["first_track"], layer["last_track"]+1, layer["pitch"])
            width = layer["width"]
            print(layer["name"], layer["direction"], width, layer["default_spacing"],
                  max(0.0, (layer["min_area"]/width-width)/dbu), len(tracks), file=f)
            print(*tracks, file=f)
            caps = capacities(layer, edges, obs[i]) if level else [0]*(nx*ny)
            if reuse:
                caps = reuse.capacity(caps, level, ny)
            print(" ".join(map(str, caps)), file=f)
        for parent in plan["parents"]:
            drivers = 0
            for sub in parent["subnets"]:
                key = "n" + str(sub["route_index"])
                entries = list(pin_info(merged, meta, sub, terms, layers, edges, bottom))
                ndrv = sum(p[3] for p in entries)
                drivers += ndrv
                print(key, quote(parent["name"]), sub["die"], int(parent["cross_die"]), len(entries), file=f)
                for kind, inst, pin, real_driver, points in entries:
                    # The sink side enters at the boundary geometrically. STA
                    # uses only the physical driver on the source die.
                    if reuse and kind == "H":
                        inst = reuse.alias[inst]
                    driver = real_driver or (kind == "H" and not ndrv)
                    print(kind, quote(inst), quote(pin), int(driver), len(points),
                          *(v for pt in points for v in pt), file=f)
                nets[key] = sub
            require(drivers == 1, f"Expected one real driver for {parent['name']}, got {drivers}")
    return layers, edges, bottom, nets


def commit_moves(stream, merged, meta, plan, planned, reuse=None):
    header = stream.readline().split()
    require(len(header)==3 and header[0]=="PIN3D_JOINT_ROUTES_V1", "Missing joint result")
    count, callbacks = map(int, header[1:])
    require(0 <= count <= len(plan["terminals"]) and callbacks>0, "Invalid HBT/STA results")
    legal = {(s["x"],s["y"]):s for s in meta["sites"] if not s["blocked"]}
    by_name = {t["name"]:t for t in plan["terminals"]}
    seen = set()
    moves = []
    for _ in range(count):
        name, a, b, x, y = stream.readline().split()
        if reuse:
            require(name in reuse.movable, f"Attempted move of retained HBT {name}")
            name = reuse.movable[name]
        a,b,x,y = map(int, (a,b,x,y))
        t = by_name.get(name)
        require(t and name not in seen and [a,b]==t["position"] and (a,b)!=(x,y),
                f"Unknown, stale or repeated HBT move {name}")
        require((x,y) in legal, f"Blocked or off-track destination for {name}")
        # The retained borrowing terminals are materialized only after
        # committing these moves. Their sites are occupied already.
        if reuse:
            require((x,y) not in reuse.reserved, f"Move onto retained borrowing site for {name}")
        seen.add(name)
        moves.append(dict(name=name, before=[a,b], after=[x,y]))
    # Validate destinations as a batch, including any sites never moved.
    for move in moves:
        t = by_name[move["name"]]
        x,y = move["after"]
        xl,xh,yl,yh = merged["terminal_shape_template"]
        box = [x+xl,x+xh,y+yl,y+yh]
        t.update(position=[x,y], bounds=box, site_id=legal[x,y]["id"])
        other = planned["terminals"][t["id"]]
        other.update(position=[x,y])
        other["port"]["bounds"] = box
    validate_plan(meta, merged, plan, planned)
    return callbacks, moves


def joint_env(source, meta, engine, flute, threads, repair_dir=None):
    env = {k:v for k,v in os.environ.items()
           if not k.startswith(("MYGR_", "PIN3D_JOINT_")) and k not in ("F3DGR_QUALITY_PROFILE", "F3DGR_POST_ROUTE_TCL")}
    # Use the pinned V4 routing knobs, without the contest guide/ODB commit
    # hook. Output is verified and materialized against Pin3D's physical LEFs.
    settings = (HERE/"f3dgr_engine"/"joint.env").read_text().split()
    env.update(dict(token.split("=",1) for token in settings))
    sharing = os.environ.get("F3DGR_METAL_SHARING", "1")
    require(sharing in ("0", "1"), "F3DGR_METAL_SHARING must be 0 or 1")
    env.update(MYGR_FLOW="timing3d", MYGR_PIN3D_NO_SHARING="0" if sharing == "1" else "1",
               MYGR_CONTEST_METAL_SHARING_CONTRACT=sharing, MYGR_MOVE_INPUT_HBT="1",
               MYGR_UNIFIED_COST="1", MYGR_TIMING_OWNER="1", MYGR_STA_FULL="1",
               OMP_NUM_THREADS=str(threads), OMP_THREAD_LIMIT=str(threads),
               PIN3D_JOINT_INPUT=str(engine/"joint.problem"), PIN3D_JOINT_OUTPUT=str(engine/"joint.out"),
               PIN3D_JOINT_DEF=str(source/"4_cts.def"), PIN3D_JOINT_SDC=str(source/"4_cts.sdc"),
               PIN3D_JOINT_LEFS=" ".join(map(tcl_word,meta["lefs"])),
               PIN3D_JOINT_FLUTE=str(flute), PIN3D_JOINT_THREADS=str(threads))
    if repair_dir:
        env["PIN3D_JOINT_REPAIR_DIR"] = str(repair_dir)
    return env


def check_final_rc(log, subnets, bonds, reuse=None):
    """Reject an older or partial binary that priced only the initial trees."""
    parents = subnets - bonds
    active = len(reuse.delta.active) if reuse else parents
    trees = len(reuse.active_keys) if reuse else subnets
    physical = f"[pin3d-final-rc] physical=1 trees={trees} failed=0 parents={active}"
    replay = f"PIN3D_JOINT_RC_REPLAY retained={parents-active} active={active} total={parents}"
    sent = f"PIN3D_JOINT_FINAL_RC parents={parents} expected={parents}"
    # Each phase owns a separate process and a fresh log. Count actual
    # records, so contradictory or duplicate coverage cannot pass.
    expected = [physical] if active else []
    if reuse:
        expected.extend([replay])
    expected.append(sent)
    prefixes = ("[pin3d-final-rc] ", "PIN3D_JOINT_RC_REPLAY ", "PIN3D_JOINT_FINAL_RC ")
    with log.open() as stream:
        records = [line.strip() for line in stream if line.lstrip().startswith(prefixes)]
    require(records == expected, "Missing or inconsistent final physical RC coverage")
    if reuse:
        retained = f"PIN3D_JOINT_RETAINED boxes={subnets-trees} portals={len(reuse.cells)}"
        with log.open() as stream:
            counts = [line.strip() for line in stream if line.startswith("PIN3D_JOINT_RETAINED ")]
        require(counts == [retained], "Incorrect retained subnet or portal count")
    return parents


def local_anchors(path, log, prefix="PIN3D_LOCAL_ACCESS common_m1="):
    """Check per-pass point records. Legacy common-M1 anchors are separate."""
    with log.open() as stream:
        counts = [int(line[len(prefix):]) for line in stream if line.startswith(prefix)]
    if not counts and not path.exists():
        return {}  # No records of this type from this driver.
    require(len(counts) == 1 and path.is_file(), "Missing joint local access evidence")
    result = {}
    for line in path.read_text().splitlines():
        key, layer, x, y = line.split()
        require(key not in result, f"Duplicate local access point on {key}")
        result[key] = (int(layer), int(x), int(y))
    require(counts == [len(result)], "Incomplete joint local access evidence")
    return result


def route_joint(run, exe, flute, threads, source, repair_dir=None, *,
                previous=None, repair_step=None, expand=(), save_rc=False):
    work = run.work
    engine = work/"engine"
    engine.mkdir()
    merged = read_json(work/"merged_design.json")
    meta = read_json(work/"adapter.json")
    # Pin3D does not model HBTs as dbInsts. Make one legal starting identity
    # per cut net. The upstream Plan and timing3d can change every location.
    plan, planned = make_plan(merged, meta["sites"])
    reuse = None
    if previous is not None:
        from f3dgr_incremental import prepare
        from joint_reuse import Reuse
        delta = prepare(previous, merged, meta, plan, planned, expand=expand)
        tile, edges, _, _ = layout(merged, meta["profile"])
        reuse = Reuse(delta, plan, tile, [axis[0] for axis in edges])
    owners = validate_plan(meta, merged, plan, planned)
    require(len(owners)==sum(n["terminal_removed"] for n in merged["nets"]), "Initial bond count mismatch")
    (engine/"hbt_seed.json").write_text(json.dumps(plan["terminals"])+"\n")
    layers, edges, bottom, nets = write_joint(engine/"joint.problem", merged, meta, plan, reuse)
    env = joint_env(source,meta,engine,flute,threads,repair_dir)
    if save_rc or reuse:
        env["PIN3D_JOINT_RC_OUT"] = str(engine/"joint.rc")
    if repair_step:
        require(repair_dir, "A repair step requires a checkpoint destination")
        env["PIN3D_JOINT_REPAIR_STEP"] = repair_step
    if reuse:
        info = reuse.configure(engine, previous, env)
        run.metadata["incremental"] = {k: v for k, v in info.items()
                                       if k not in ("aliases", "retained_borrow_sites","active_parents")}
        run.metadata["incremental"]["rerouted_parents"] = len(delta.active)
        print(f"[F3DGR] active={len(delta.active)} retained={len(reuse.frozen)} "
              f"movable_hbts={len(reuse.movable)}", flush=True)
    run.command("f3dgr-joint", [exe, "-no_init", "-threads", threads, "-exit", HERE/"joint_sta.tcl"],env)
    rc_count = check_final_rc(work / "logs/f3dgr-joint.log", len(nets), len(owners), reuse)
    if repair_step:
        with (work/"logs/f3dgr-joint.log").open() as log:
            reported = [line.strip() for line in log if line.startswith("PIN3D_JOINT_REPAIR_STEP ")]
        require(reported == [f"PIN3D_JOINT_REPAIR_STEP step={repair_step}"], "Wrong native repair step")
    sharing = env["MYGR_PIN3D_NO_SHARING"] == "0"
    borrowed = []
    with (engine/"joint.out").open() as stream:
        callbacks, moves = commit_moves(stream, merged, meta, plan, planned, reuse)
        if sharing:
            records = reuse.sharing_stream(stream) if reuse else stream
            borrowed = commit_sharing(records, merged, meta, plan, planned, nets, edges,
                                      retained=reuse.fixed_portals if reuse else None)
        with (engine/"joint.routes").open("x") as routes:
            if reuse:
                reuse.merge_routes(stream, routes, nets)
            else:
                shutil.copyfileobj(stream, routes)
    terms = {t["id"]:t for t in plan["terminals"]}
    data = {key:(sub,[p[-1] for p in pin_info(merged,meta,sub,terms,layers,edges,bottom)])
            for key,sub in nets.items()}
    log = work/"logs/f3dgr-joint.log"
    anchors = local_anchors(engine/"joint.out.local", log)
    point_file = engine/"joint.out.points"
    points = local_anchors(point_file, log, "PIN3D_LOCAL_POINTS count=")
    if reuse:
        require(points.keys() <= reuse.active_keys, "Inactive local point in joint output")
        points.update(reuse.frozen_points)
    stats = read_routes(engine/"joint.routes", layers, edges, data,
                        [merged["layers"][i]["direction"] for i in layers],
                        local_anchors=anchors, local_points=points if point_file.exists() else None)
    if reuse:
        reuse.verify(plan)
    stats["local_access_resolved"] = len(anchors)
    for sub in nets.values():
        require(all(int(g["layer"]>merged["boundary"])==sub["die"] for g in sub["guides"]),
                "Guide crosses the bonding interface")
    bonds = len(owners) + 2 * len(borrowed)
    require(len(plan["terminals"]) == bonds and len(nets) == rc_count + bonds,
            "Borrowed routes changed the logical or physical network count")
    stats.update(hbt_count=bonds, hbt_moved=len(moves), metal_sharing=sharing,
                 mandatory_hbts=len(owners), added_hbts=2*len(borrowed), sharing_nets=len(borrowed),
                 timing_callbacks=callbacks, final_rc_parents=rc_count, grid=[len(e)-1 for e in edges],
                 layers=[merged["layers"][i]["name"] for i in layers], bottom_levels=bottom,
                 mode="timing3d", grid_pitch_dbu=edges[0][1]-edges[0][0])
    plan.update(engine="f3dgr", operation="route", routing_performed=True,
                cost_model="timing3d_passive", metal_sharing=sharing)
    run.metadata["planning"] = stats
    for name, obj in (("route_plan",plan),("routed_design",planned),("f3dgr_summary",stats),("hbt_moves",moves),
                      ("hbt_sharing",borrowed)):
        with (engine/f"{name}.json").open("x") as out:
            json.dump(obj,out,separators=(",",":"))
    neighbors = set()
    if save_rc or reuse:
        from f3dgr_incremental import seal, overflow_neighbors
        if reuse:
            neighbors = overflow_neighbors(delta, merged, meta, plan, engine/"joint.routes")
            run.metadata["incremental"]["overflow_neighbors"] = sorted(neighbors)
        seal(work, engine/"joint.rc")
    run.save("running")
    return neighbors
