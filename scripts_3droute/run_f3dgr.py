#!/usr/bin/env python3
"""Plan HBTs, then route a portable Union 4_cts checkpoint with fixed HBTs.

Only the assembled and checked 5_route DEF/Verilog/SDC triple is published.
All engine databases, guides, requests and logs stay in a separate work directory.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
import hashlib
import json
import mmap
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "util"))
from check_handoff import check_handoff, check_input
from stage_exchange import checkpoint


def digest(path):
    result = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def write_json(path, value):
    Path(path).write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")


def tcl_word(value):
    text = str(value)
    for character in ('\\', '"', '$', '[', ']'):
        text = text.replace(character, '\\' + character)
    return '"' + text.replace('\n', '\\n').replace('\r', '\\r') + '"'


def regular(path):
    path = Path(path).absolute()
    if path.is_symlink() or not path.is_file() or not path.stat().st_size:
        raise ValueError(f"Expected a nonempty regular file: {path}")
    return path


def executable(value, label):
    candidate = shutil.which(str(value)) if value else None
    if not candidate:
        raise ValueError(f"Set {label} to an executable (got {value!r})")
    return str(Path(candidate).resolve())


def require_stack_router(path, setting="F3DGR_STACK_OPENROAD"):
    # The supported build links the barrier statically. Reject a stock
    # binary before an expensive GR. Activation is checked again at runtime.
    with regular(path).open("rb") as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as image:
        if image.find(b"PIN3D_DRT_BARRIER_ACTIVE") < 0:
            raise ValueError(f"{setting} lacks the Pin3D routing barrier. "
                             "Rebuild OpenROAD-Research with src/3dgr and stack isolation")


def metal_sharing_enabled(mode):
    value = os.getenv("F3DGR_METAL_SHARING", "1" if mode == "joint" else "0")
    if value not in ("0", "1"):
        raise ValueError("F3DGR_METAL_SHARING must be 0 or 1")
    if value == "1" and mode != "joint":
        raise ValueError("F3DGR_METAL_SHARING=1 requires F3DGR_MODE=joint")
    return value == "1"


def check_joint_planning(run):
    """Check each GR pass independently. Cell repair can change the cut nets."""
    policy = run.metadata["routing_policy"]["metal_sharing"]
    stats = run.metadata.get("planning", {})
    if stats.get("metal_sharing") is not policy:
        raise ValueError("Joint GR did not confirm the requested F3DGR_METAL_SHARING policy")
    counts = {name: stats.get(name) for name in ("sharing_nets", "added_hbts", "mandatory_hbts", "hbt_count")}
    if (any(type(n) is not int or n < 0 for n in counts.values())
            or (not policy and counts["sharing_nets"])
            or counts["added_hbts"] != 2 * counts["sharing_nets"]
            or counts["hbt_count"] != counts["mandatory_hbts"] + counts["added_hbts"]):
        raise ValueError(f"Inconsistent joint GR metal sharing counts: {counts}")
    print(f"[F3DGR] {run.work.name}: sharing_nets={counts['sharing_nets']} "
          f"added_hbts={counts['added_hbts']} mandatory_hbts={counts['mandatory_hbts']} "
          f"hbt_count={counts['hbt_count']}", flush=True)
    return dict(metal_sharing=policy, **counts)


def gcell_pitch(value):
    """Keep decimal text intact until the adapter knows the design DBU."""
    try:
        pitch = Decimal(value)
    except InvalidOperation as exc:
        raise argparse.ArgumentTypeError("expected a positive GCell pitch in microns") from exc
    if not pitch.is_finite() or pitch <= 0:
        raise argparse.ArgumentTypeError("expected a positive GCell pitch in microns")
    return value


def arguments(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--check-tools", action="store_true",
                   help="Validate resolved router dependencies before cleaning a full-flow variant.")
    p.add_argument("--guides-only", action="store_true",
                   help="F3DGR diagnostic run. Check both guide sets, never publish a routed checkpoint.")
    p.add_argument("--drc-report", type=Path, help="Publish assembled DRC for TaiWei ord-final")
    p.add_argument("--input", type=Path, default=os.getenv("TAIWEI_INPUT_DIR"))
    p.add_argument("--output", type=Path, default=os.getenv("TAIWEI_OUTPUT_DIR"))
    p.add_argument("--work-dir", type=Path, help="New or empty private directory")
    p.add_argument("--work-root", type=Path, default=os.getenv("F3DGR_WORK_ROOT"),
                   help="Create a unique run directory below this root")
    p.add_argument("--platform", default=os.getenv("PLATFORM"))
    p.add_argument("--design", default=os.getenv("DESIGN_NICKNAME"))
    p.add_argument("--profile", type=Path, default=os.getenv("F3DGR_PROFILE"))
    p.add_argument("--rcx-rules", type=Path, default=os.getenv("RCX_RULES"),
                   help="Union RCX rules; extraction also checks final wire connectivity")
    p.add_argument("--lef", action="append", type=Path,
                   help="Repeat in read order, technology first; otherwise use LEF_FILES")
    p.add_argument("--f3dgr-exe", default=os.getenv("F3DGR_EXE"),
                   help="Fixed-mode CLI (defaults to $ORFS_DIR/tools/install/OpenROAD/bin/pin3d_f3dgr)")
    p.add_argument("--f3dgr-mode", choices=("fixed", "joint"), default=os.getenv("F3DGR_MODE", "joint"))
    p.add_argument("--f3dgr-joint-openroad", default=os.getenv("F3DGR_JOINT_OPENROAD"),
                   help="Joint F3DGR binary (defaults to --openroad)")
    p.add_argument("--f3dgr-drt-mode", choices=("split", "stack"), default=os.getenv("F3DGR_DRT_MODE"))
    p.add_argument("--f3dgr-stack-openroad", default=os.getenv("F3DGR_STACK_OPENROAD"),
                   help="Barrier-enabled TritonRoute binary for one fixed-HBT stack pass (defaults to --openroad)")
    p.add_argument("--f3dgr-repair", type=int, choices=(0, 1), default=os.getenv("F3DGR_REPAIR"))
    p.add_argument("--f3dgr-incremental", type=int, choices=(0, 1), default=os.getenv("F3DGR_INCREMENTAL", "0"),
                   help="Use a full joint GR followed by per-phase incremental routing and RC refresh")
    p.add_argument("--flute-dir", type=Path, default=os.getenv("F3DGR_FLUTE_DIR") or None,
                   help="FLUTE lookup tables (defaults to $ORFS_DIR/tools/OpenROAD/src/3dgr/etc)")
    for side in ("bottom", "top"):
        p.add_argument(f"--f3dgr-{side}-gcell-um", type=gcell_pitch,
                       default=os.getenv(f"F3DGR_{side.upper()}_GCELL_UM") or None,
                       help=f"Override the {side} DRT guide and GCell pitch in microns (stack uses the finer grid)")
    p.add_argument("--f3dgr-check-openroad",
                   help="OpenROAD build for the assembled F3DGR DRC/RCX check only")
    p.add_argument("--openroad", default=os.getenv("OPENROAD_EXE", "openroad"))
    p.add_argument("--openroad-python", default=os.getenv("OPENROAD_PYTHON_EXE"),
                   help="OpenROAD with Python/OpenDB support (defaults to --openroad)")
    p.add_argument("--threads", type=int, default=os.getenv("NUM_CORES", "1"))
    p.add_argument("--physical", action="store_true", help="Also run Union's native handoff checks")
    p.add_argument("--in-place", action="store_true",
                   help="Make only: publish into the existing input checkpoint directory")
    args = p.parse_args(argv)
    joint = args.f3dgr_mode == "joint"
    if args.f3dgr_drt_mode is None:
        # Match the platform default when invoked directly, without Make.
        args.f3dgr_drt_mode = "stack" if joint and args.platform != "asap7_nangate45_3D" else "split"
    skip = os.getenv("SKIP_GRT_REPAIR") == "1"
    if args.f3dgr_repair is None:
        args.f3dgr_repair = int(joint and not skip)
    elif args.f3dgr_repair == 1 and skip:
        p.error("F3DGR_REPAIR conflicts with SKIP_GRT_REPAIR=1")
    args.openroad_python = args.openroad_python or args.openroad
    args.f3dgr_joint_openroad = args.f3dgr_joint_openroad or args.openroad
    args.f3dgr_stack_openroad = args.f3dgr_stack_openroad or args.openroad
    if args.check_tools and (args.guides_only or args.in_place or args.drc_report):
        p.error("--check-tools cannot run or publish a route")
    if not args.platform or (not args.check_tools and (args.input is None or args.output is None)):
        p.error("--input, --output and --platform (or corresponding environment) are required")
    if not 1 <= args.threads <= 32 or os.getenv("F3DGR_MAX_DRC", "0") != "0":
        p.error("F3DGR needs 1 to 32 threads and max-drc 0")
    if args.guides_only and (args.in_place or args.drc_report):
        p.error("--guides-only requires F3DGR with a separate output directory and no DRC publication")
    if args.f3dgr_mode not in ("fixed", "joint") or args.f3dgr_repair not in (0, 1):
        p.error("Expected F3DGR_MODE=fixed|joint and F3DGR_REPAIR=0|1")
    if args.f3dgr_repair and args.f3dgr_mode != "joint":
        p.error("Cell repair requires F3DGR joint routing")
    if args.f3dgr_incremental not in (0, 1) or (args.f3dgr_incremental and not args.f3dgr_repair):
        p.error("F3DGR_INCREMENTAL=1 requires F3DGR_REPAIR=1")
    if args.f3dgr_incremental:
        from joint_phases import repair_steps
        try:
            repair_steps()
        except ValueError as exc:
            p.error(str(exc))
    if args.f3dgr_drt_mode not in ("split", "stack"):
        p.error("Expected F3DGR_DRT_MODE=split|stack")
    try:
        metal_sharing_enabled(args.f3dgr_mode)
    except ValueError as exc:
        p.error(str(exc))
    args.f3dgr_check_openroad = args.f3dgr_check_openroad or os.getenv("F3DGR_CHECK_OPENROAD") or None
    orfs = Path(os.getenv("ORFS_DIR") or ROOT.parent / "ORFS-Research")
    args.f3dgr_exe = args.f3dgr_exe or str((orfs / "tools/install/OpenROAD/bin/pin3d_f3dgr").resolve())
    args.flute_dir = (args.flute_dir or orfs / "tools/OpenROAD/src/3dgr/etc").resolve()
    return args


class Run:
    def __init__(self, work, metadata, started=None):
        self.work = work
        self.metadata = metadata
        self.started = time.monotonic() if started is None else started
        (work / "logs").mkdir()
        (work / "requests").mkdir()
        self.save("running")

    def save(self, status, **extra):
        self.metadata.update(status=status, elapsed_seconds=time.monotonic() - self.started, **extra)
        write_json(self.work / "run.json", self.metadata)

    def command(self, name, argv, env=None):
        log = self.work / "logs" / f"{name}.log"
        print(f"[{self.metadata['backend'].upper()}] {name}: {shlex.join(map(str, argv))}", flush=True)
        start = time.monotonic()
        with log.open("xb") as out:
            result = subprocess.run(list(map(str, argv)), env=env, stdout=out, stderr=subprocess.STDOUT)
        self.metadata["steps"].append(dict(name=name, argv=list(map(str, argv)),
                                           elapsed_seconds=time.monotonic() - start,
                                           exit_code=result.returncode, log=str(log)))
        self.save("running")
        if result.returncode:
            raise ValueError(f"{name} exited {result.returncode}; see {log}")

    def adapter(self, python_exe, name, **request):
        path = self.work / "requests" / f"{name}.json"
        write_json(path, dict(command=name, work_dir=str(self.work), **request))
        self.command(name, [python_exe, "-no_init", "-python", "-exit", ROOT / "scripts_3droute/odb_adapter.py"],
                     dict(os.environ, F3DGR_ADAPTER_REQUEST=str(path)))


def publish(staged, output, *, in_place=False):
    names = [f"5_route.{ext}" for ext in ("def", "v", "sdc")]
    checkpoint(staged, "5_route", exact=True)
    if not in_place and any(output.iterdir()):
        raise ValueError(f"Output must remain empty until publication: {output}")
    for name in names:
        temporary = None
        try:
            with tempfile.NamedTemporaryFile(prefix=f".{name}.f3dgr-", dir=output, delete=False) as dst:
                temporary = Path(dst.name)
                with (staged / name).open("rb") as src:
                    shutil.copyfileobj(src, dst)
            os.replace(temporary, output / name)
        finally:
            if temporary is not None:
                temporary.unlink(missing_ok=True)
    # load_design prefers a native ODB when present. Never leave an older route
    # database beside the newly assembled portable checkpoint.
    if in_place:
        (output / "5_route.odb").unlink(missing_ok=True)


def route(args):
    started = time.monotonic()
    started_at = datetime.now(timezone.utc).isoformat()
    stacked = args.f3dgr_drt_mode == "stack"
    backend = "f3dgr"
    joint = args.f3dgr_mode == "joint"
    repair = joint and bool(args.f3dgr_repair)
    # Mixed private DEFs still load the complete technology. Exclude the
    # opposite tier from via access as well as checking the final shapes.
    isolate = stacked or (joint and args.platform == "asap7_nangate45_3D")
    sharing = metal_sharing_enabled(args.f3dgr_mode)
    if joint:
        router = executable(args.f3dgr_joint_openroad, "F3DGR_JOINT_OPENROAD")
        if repair:
            with regular(router).open("rb") as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as image:
                if image.find(b"::pin3d_with_repair_rc") < 0:
                    raise ValueError("F3DGR_JOINT_OPENROAD lacks per-phase repair RC support. "
                                     "Rebuild OpenROAD-Research with src/3dgr")
                if args.f3dgr_incremental and any(image.find(tag) < 0 for tag in (
                        b"PIN3D_JOINT_RC_REPLAY", b"PIN3D_JOINT_RETAINED_PORTALS")):
                    raise ValueError("F3DGR_JOINT_OPENROAD lacks incremental RC checkpoint support. "
                                     "Rebuild OpenROAD-Research with src/3dgr")
    else:
        router = executable(args.f3dgr_exe, "F3DGR_EXE")
    flute = args.flute_dir.resolve()
    lut_hashes = {name: digest(regular(flute / name)) for name in ("POST9.dat", "POWV9.dat")}
    openroad = executable(args.openroad, "OPENROAD_EXE")
    drt = (executable(args.f3dgr_stack_openroad, "F3DGR_STACK_OPENROAD")
           if stacked and not args.guides_only else openroad)
    if isolate and not args.guides_only:
        require_stack_router(drt, "F3DGR_STACK_OPENROAD" if stacked else "OPENROAD_EXE")
    checker = openroad
    if args.f3dgr_check_openroad and not args.guides_only:
        checker = executable(args.f3dgr_check_openroad, "F3DGR_CHECK_OPENROAD")
    python_exe = executable(args.openroad_python, "OPENROAD_PYTHON_EXE")
    profile = regular(args.profile or ROOT / "platforms" / args.platform / "f3dgr.json")
    if not args.rcx_rules:
        raise ValueError("Supply --rcx-rules or invoke through Make with RCX_RULES for final connectivity checking")
    rcx_rules = regular(args.rcx_rules)
    lefs = [regular(path) for path in (args.lef or shlex.split(os.getenv("LEF_FILES", "")))]
    if not lefs:
        raise ValueError("Supply --lef in read order, or invoke through Make with LEF_FILES")
    if args.check_tools:
        print(f"[{backend.upper()}] route dependencies verified for {args.platform}")
        return
    source, output = args.input.absolute(), args.output.absolute()
    if args.in_place != (source.resolve() == output.resolve()):
        raise ValueError("Same-directory publication requires --in-place; otherwise use a separate empty output")
    if source.is_symlink() or output.is_symlink():
        raise ValueError("Checkpoint directories must not be symlinks")
    before = checkpoint(source, "4_cts", exact=not args.in_place)
    check_input(source, "4_cts")
    output.mkdir(parents=True, exist_ok=True)
    if not args.in_place and any(output.iterdir()):
        raise ValueError(f"Output must be empty: {output}")
    if args.work_dir:
        work = args.work_dir.absolute()
        if work.is_symlink():
            raise ValueError("Work directory must not be a symlink")
        work.mkdir(parents=True, exist_ok=True)
        if any(work.iterdir()):
            raise ValueError(f"Use a new or empty work directory: {work}")
    else:
        parent = (args.work_root or output.parent / f"{backend}-work").absolute()
        parent.mkdir(parents=True, exist_ok=True)
        work = Path(tempfile.mkdtemp(prefix="run-", dir=parent))
    if any(work == p or p in work.parents or work in p.parents for p in (source, output)):
        raise ValueError("Keep the work directory separate from input and output")
    run = Run(work, dict(schema_version=1, backend=backend, platform=args.platform,
                         started_at=started_at,
                         design=args.design, input=str(source), output=str(output),
                         input_sha256=before, profile_sha256=digest(profile),
                         rcx_rules_sha256=digest(rcx_rules),
                         lef_sha256={str(p): digest(p) for p in lefs},
                         executables={backend: router, "openroad": openroad, "openroad_python": python_exe,
                                      "assembled_checker": checker, "detailed_router": drt},
                         executable_sha256={p: digest(p) for p in {router, openroad, python_exe, checker, drt}},
                         drt_mode=args.f3dgr_drt_mode,
                         threads=args.threads, grt_engine=backend,
                         routing_policy=dict(timing_driven=joint, cell_repair=repair,
                                             hbt_positions="movable_until_drt" if joint else "fixed",
                                             timing_evaluation="joint_and_assembled" if joint else "assembled_full_stack"),
                         routing_environment={key: os.environ[key] for key in (
                             "F3DGR_INCREMENTAL", "TIMING_DRIVEN_ROUTING", "GLOBAL_ROUTE_ARGS", "DETAILED_ROUTE_ARGS",
                             "DETAILED_ROUTE_END_ITERATION", "F3DGR_DRT_ITERATIONS", "DB_PROCESS_NODE",
                             "OR_K", "SKIP_GRT_REPAIR", "SKIP_DRT_REPAIR",
                             "SKIP_GRT_REPAIR_DESIGN", "SKIP_GRT_REPAIR_TIMING", "SKIP_GRT_REPAIR_SETUP",
                             "SKIP_GRT_REPAIR_HOLD", "PIN3D_ALLOW_NET_FLOW", "TIER_ALLOW_NET", "ALLOW_NET",
                             "SKIP_PIN_SWAP", "SKIP_GATE_CLONING", "SKIP_BUFFER_REMOVAL", "TNS_END_PERCENT",
                             "SETUP_SLACK_MARGIN", "HOLD_SLACK_MARGIN",
                             "MAX_REPAIR_ANTENNAS_ITER_DRT") if key in os.environ},
                         hbt_mode="joint_timing3d" if joint else "fixed_hbt_hpwl",
                         max_drc=0, steps=[]), started)
    print(f"[{backend.upper()}] work directory: {work}", flush=True)
    try:
        overrides = {side + "_drt_gcell_pitch_um": value for side, value in (
            ("bottom", args.f3dgr_bottom_gcell_um), ("top", args.f3dgr_top_gcell_um))
            if value is not None}
        if overrides:
            run.metadata["grid_overrides"] = overrides
        export = dict(lefs=list(map(str, lefs)), profile=str(profile), **overrides)
        export["drt_mode"] = args.f3dgr_drt_mode
        routed_source, expected = source, before
        run.metadata["flute_sha256"] = lut_hashes
        run.metadata["routing_policy"]["metal_sharing"] = sharing
        if "F3DGR_METAL_SHARING" in os.environ:
            run.metadata["routing_environment"]["F3DGR_METAL_SHARING"] = os.environ["F3DGR_METAL_SHARING"]
        if joint:
            from f3dgr_joint import route_joint
        if repair:
            from repair_contract import validate_repair
            from joint_phases import repair_steps, solve
            incremental = bool(args.f3dgr_incremental)
            phases = repair_steps() if incremental else [None]
            run.metadata["routing_policy"]["incremental"] = incremental
            run.metadata["routing_policy"]["repair_rc"] = "placement_changed_nets_per_phase"
            previous = None
            stages = []
            for number, phase in enumerate(phases):
                stage_dir = work / ("pre-repair" if not number else "before-" + phase)
                stage_dir.mkdir()
                current = Run(stage_dir, dict(backend=backend, input_sha256=expected, steps=[],
                                              repair_step=phase, input=str(routed_source),
                                              routing_policy=run.metadata["routing_policy"].copy()))
                repaired = (work if number == len(phases)-1 else stage_dir) / "repaired"
                try:
                    current.adapter(python_exe, "export", input_def=str(routed_source / "4_cts.def"), **export)
                    if incremental:
                        solve(current, router, flute, args.threads, routed_source, previous, phase, repaired)
                    else:
                        route_joint(current, router, flute, args.threads, routed_source, repair_dir=repaired)
                    planning = check_joint_planning(current)
                    if checkpoint(routed_source, "4_cts") != expected:
                        raise ValueError("Joint repair changed its input checkpoint")
                    expected = checkpoint(repaired, "4_cts")
                    check_input(repaired, "4_cts")
                    structural = validate_repair(routed_source, repaired)
                    handoff = check_handoff(routed_source, "4_cts", repaired, "4_cts", stage="design-opt",
                                            edit_mode="netlist", platform=args.platform,
                                            design=args.design, physical=args.physical)
                    current.save("repaired", output_sha256=expected, structure=structural, checks=handoff)
                    stages.append(dict(directory=str(stage_dir), step=phase, sha256=expected,
                                       planning=planning, structure=structural))
                    if incremental:
                        run.metadata["repair"] = dict(stages=stages, sha256=expected, directory=str(work/"pre-repair"),
                                                      planning=stages[0]["planning"])
                    else:
                        run.metadata["repair"] = dict(directory=str(stage_dir), sha256=expected,
                                                      planning=planning, structure=structural)
                    run.save("running")
                    routed_source, previous = repaired, stage_dir
                except BaseException as exc:
                    current.save("failed", error=str(exc))
                    raise
        run.adapter(python_exe, "export", input_def=str(routed_source / "4_cts.def"), **export)
        engine = work / "engine"
        if joint:
            if args.f3dgr_incremental:
                solve(run, router, flute, args.threads, routed_source, previous)
            else:
                route_joint(run, router, flute, args.threads, routed_source)
            check_joint_planning(run)
            if checkpoint(routed_source, "4_cts") != expected:
                raise ValueError("Joint routing changed its checkpoint")
        else:
            from f3dgr import route_f3dgr
            route_f3dgr(run, router, flute, args.threads)
        run.adapter(python_exe, "materialize", route_plan=str(regular(engine / "route_plan.json")),
                    routed_design=str(regular(engine / "routed_design.json")),
                    grt_engine=backend, drt_mode=args.f3dgr_drt_mode, isolate=isolate)
        targets = ({"stack": work / "stack"} if stacked else
                   {die: work / "dies" / die for die in ("bottom", "top")})
        if isolate:
            from stack_input import stack_layers
            bottom, top = stack_layers(json.loads(profile.read_text()))
            barrier = bottom[-1] + "," + top[0]
            run.metadata["routing_policy"]["drt_barrier"] = barrier
        if stacked:
            regular(work / "stack/hbt.lef")
        if args.guides_only:
            for directory in targets.values():
                regular(directory / "input.def")
                regular(directory / "route.guide")
            if checkpoint(source, "4_cts", exact=True) != before:
                raise ValueError("Input checkpoint changed while generating F3DGR guides")
            run.save("guides_only", detailed_routing_performed=False)
            print(f"[F3DGR] guide generation only, no route publication: {work}", flush=True)
            return work
        counts, die_routes = {}, {}
        for die, die_dir in targets.items():
            env = dict(os.environ, F3DGR_DIE_DIR=str(die_dir), F3DGR_THREADS=str(args.threads))
            env.pop("PIN3D_DRT_BARRIER", None)
            if isolate:
                env["PIN3D_DRT_BARRIER"] = barrier
            run.command(f"route-{die}", [drt, "-no_init", "-threads", args.threads, "-exit",
                                       ROOT / "scripts_3droute/route_die.tcl"], env)
            regular(die_dir / "routed.def")
            status = json.loads(regular(die_dir / "route_status.json").read_text())
            if isolate:
                with regular(work / f"logs/route-{die}.log").open(errors="replace") as log:
                    active = any(line.strip() == f"PIN3D_DRT_BARRIER_ACTIVE {barrier}" for line in log)
                if not active or status.get("fixed_geometry_unchanged") is not True:
                    raise ValueError(f"{die} DRT did not confirm the routing barrier and fixed geometry")
                status["verified_barrier"] = barrier
            elif status.get("fixed_geometry_unchanged") is not True:
                raise ValueError(f"{die} DRT did not confirm fixed HBT and pin geometry")
            if status.get("grt_engine") != backend or status.get("grt_executed") is not False:
                raise ValueError(f"{die} did not execute the requested GRT backend")
            if status.get("design_is_routed") is not True:
                raise ValueError(f"{die} is not completely routed; see {die_dir}")
            count = status.get("drc_count")
            if type(count) is not int:
                raise ValueError(f"{die} did not report an integer DRC count")
            counts[die] = count
            die_routes[die] = status
            run.save("running", drc_counts=counts, die_routes=die_routes)
        # A completed bottom run with DRCs does not prevent us from diagnosing
        # the top independently. Neither side may publish a partial checkpoint.
        failures = [f"{die} has {n} DRCs (allowed 0); see {targets[die]}"
                    for die, n in counts.items() if n != 0]
        if failures:
            raise ValueError("; ".join(failures))
        staged = work / "assembled"
        routed_defs = {name + "_def": str(directory / "routed.def") for name, directory in targets.items()}
        run.adapter(python_exe, "assemble", **routed_defs, input_v=str(routed_source / "4_cts.v"),
                    input_sdc=str(routed_source / "4_cts.sdc"), output_dir=str(staged))
        final_config = work / "requests" / "check_assembled.tcl"
        # Only Make's in-place route owns a 5_route record. Standalone
        # diagnostics must never write to a different variant's objects.
        capture = (args.in_place and os.getenv("PIN3D_RECORD_TARGET") == "ord-route-f3dgr"
                   and (os.getenv("WRITE_CHECKPOINT_MANIFEST") == "1"
                        or (os.getenv("WRITE_STAGE_METRICS") == "1" and os.getenv("SKIP_REPORT_METRICS") != "1")))
        final_config.write_text("\n".join([
            f"set record_route {int(capture)}",
            f"set route_elapsed_ms {int((time.monotonic() - started) * 1000)}",
            "set route_cts " + tcl_word(source / "4_cts.def"),
            "set f3dgr_check_lefs [list " + " ".join(tcl_word(p) for p in lefs) + "]",
            "set f3dgr_check_def " + tcl_word(staged / "5_route.def"),
            "set f3dgr_check_dir " + tcl_word(work / "final-check"),
            "set f3dgr_check_rcx " + tcl_word(rcx_rules),
        ]) + "\n")
        run.command("check-assembled", [checker, "-no_init", "-threads", args.threads, "-exit",
                                        ROOT / "scripts_3droute/check_assembled.tcl"],
                    dict(os.environ, F3DGR_CHECK_CONFIG=str(final_config)))
        final_status = json.loads(regular(work / "final-check/status.json").read_text())
        if final_status.get("connected") is not True or type(final_status.get("drc_count")) is not int:
            raise ValueError("Assembled route has no verified connectivity/DRC result")
        if final_status["drc_count"] != 0:
            raise ValueError(f"Assembled route has {final_status['drc_count']} DRCs (allowed 0)")
        checks = check_handoff(routed_source, "4_cts", staged, "5_route", stage="route",
                               platform=args.platform, design=args.design, physical=args.physical)
        if not checks["connectivity_unchanged"] or not checks["masters_unchanged"]:
            raise ValueError("Routing must preserve original cell masters and parent-net connectivity")
        if checkpoint(source, "4_cts", exact=not args.in_place) != before:
            raise ValueError(f"Input checkpoint changed while {backend.upper()} was running")
        if repair and checkpoint(routed_source, "4_cts") != expected:
            raise ValueError("Repaired handoff changed during detailed routing")
        publish(staged, output, in_place=args.in_place)
        if args.drc_report:
            shutil.copyfile(work / "final-check/drc.rpt", args.drc_report)
            args.drc_report.with_name("5_route_drc_count.txt").write_text(str(final_status["drc_count"]) + "\n")
        run.save("complete", drc_counts=counts, die_routes=die_routes, final_check=final_status, checks=checks,
                 output_sha256={f"5_route.{ext}": digest(output / f"5_route.{ext}")
                                for ext in ("def", "v", "sdc")})
        print(f"[{backend.upper()}] complete; evidence: {work / 'run.json'}", flush=True)
    except BaseException as exc:
        run.save("failed", error=str(exc))
        raise
    return work


def main():
    try:
        route(arguments())
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f"[3D route] ERROR: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
