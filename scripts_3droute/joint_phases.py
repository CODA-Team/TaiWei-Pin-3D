"""One full joint solve followed by one refresh per enabled repair phase."""
import os
import shutil


def repair_steps(env=None):
    """Mirror util.tcl resolve_repair_switch. Tcl also checks each selection."""
    env = os.environ if env is None else env

    def skip(name):
        value = env.get("SKIP_GRT_REPAIR" + name, "")
        if not value and not name:
            old = (env.get("SKIP_INCREMENTAL_REPAIR") or "0").strip().lower()
            if old not in ("0", "off", "false", "no", "disabled", "1", "on", "true", "yes", "enabled"):
                raise ValueError("Invalid SKIP_INCREMENTAL_REPAIR")
            return old in ("1", "on", "true", "yes", "enabled")
        if value not in ("", "0", "1"):
            raise ValueError(f"Invalid SKIP_GRT_REPAIR{name}")
        return value == "1"

    off, design, timing, setup, hold = map(skip, ("", "_DESIGN", "_TIMING", "_SETUP", "_HOLD"))
    phases = [phase for phase, disabled in (("design", design), ("timing", timing or (setup and hold)))
              if not disabled]
    if off or not phases:
        raise ValueError("F3DGR_INCREMENTAL requires at least one enabled GRT repair phase")
    return [tier+"_"+phase for tier in ("upper", "bottom") for phase in phases]


def _archive(run, repair_dir, reason):
    """Keep superseded candidates isolated. Only the selected ECO reaches the next phase."""
    attempts = run.metadata.setdefault("route_attempts", [])
    directory = run.work / f"candidate-{len(attempts)+1}"
    directory.mkdir()
    for filename in ("merged_design.json", "adapter.json"):
        shutil.copyfile(run.work/filename, directory/filename)
    (run.work/"engine").rename(directory/"engine")
    log = directory/"f3dgr-joint.log"
    (run.work/"logs/f3dgr-joint.log").rename(log)
    run.metadata["steps"][-1]["log"] = str(log)
    if repair_dir is not None and repair_dir.exists():
        repair_dir.rename(directory/"repaired")
    attempts.append(dict(directory=str(directory), reason=reason,
                         incremental=run.metadata.pop("incremental", {})))
    run.metadata.pop("planning", None)
    run.save("running")


def solve(run, exe, flute, threads, source, previous, repair_step=None, repair_dir=None):
    """At most one local expansion before a full solve on the same input.

    All RC, shape, contract and process errors are fatal. Only a successfully
    checked route with new capacity conflicts may request neighborhood growth.
    """
    from f3dgr_joint import route_joint
    extra = set()
    while True:
        neighbors = route_joint(run, exe, flute, threads, source, repair_dir=repair_dir,
                                previous=previous, repair_step=repair_step, expand=extra, save_rc=True)
        if not neighbors:
            return
        if not extra:
            _archive(run, repair_dir, "expand_new_overflow")
            extra = set(neighbors)
            continue
        _archive(run, repair_dir, "persistent_new_overflow")
        run.metadata["incremental"] = dict(fallback="full_after_local_expansion")
        route_joint(run, exe, flute, threads, source, repair_dir=repair_dir,
                    repair_step=repair_step, save_rc=True)
        return
