#!/usr/bin/env python3

from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import run_experiments_remote as remote
from util.compare_eval_baselines import (
    check_references, compare, evaluation_pairs, flow_variant, parse_comparison_args, selected_cases,
)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Internal CI wrapper for supported 3D flow contracts. By default it "
            "runs the supported paths only: ord-origin with native OpenROAD plus "
            "Cadence eval, and cds-origin with native Cadence plus cds-restore "
            "eval. Research-only cross-eval paths must be enabled explicitly."
        )
    )
    parser.add_argument(
        "--jobs",
        type=int,
        default=None,
        help="Local parallelism forwarded to run_experiments.py.",
    )
    parser.add_argument(
        "--host-list",
        nargs="+",
        default=None,
        help="Optional SSH host list forwarded to run_experiments.py.",
    )
    parser.add_argument(
        "--max-jobs-per-host",
        type=int,
        default=1,
        help="Forwarded to run_experiments.py when --host-list is used.",
    )
    parser.add_argument(
        "--status-interval",
        type=int,
        default=30,
        help="Status interval for run_experiments.py monitor mode.",
    )
    parser.add_argument(
        "--compare-only",
        action="store_true",
        help="Skip running experiments and compare existing outputs only.",
    )
    parser.add_argument(
        "--detach",
        action="store_true",
        help=(
            "Launch this internal CI invocation via the same detached local "
            "wrapper backend used for per-task jobs, then exit immediately."
        ),
    )
    return parse_comparison_args(parser)


def _common_runner_args(args: argparse.Namespace) -> list[str]:
    repo_root = args.repo_root.resolve()
    runner_args = [
        "--repo-root",
        str(repo_root),
        "--num-shards",
        str(args.num_shards),
        "--shard-index",
        str(args.shard_index),
        "--status-interval",
        str(args.status_interval),
    ]
    if args.jobs is not None:
        runner_args.extend(["--jobs", str(args.jobs)])
    for tech in args.tech:
        runner_args.extend(["--tech", tech])
    if args.case:
        for case in args.case:
            runner_args.extend(["--case", case])
    elif args.mode == "smoke":
        runner_args.extend(["--case", "gcd"])
    return runner_args


def _strip_flag(argv: list[str], flag: str) -> list[str]:
    out: list[str] = []
    for arg in argv:
        if arg == flag:
            continue
        out.append(arg)
    return out


def _launcher_tag(args: argparse.Namespace) -> str:
    jobs = args.jobs if args.jobs is not None else "default"
    stamp = time.strftime("%Y%m%d_%H%M%S")
    return f"internal_ci_{args.mode}_{args.flow}_jobs{jobs}_{stamp}"


def _wait_for_launch_snapshot(launch: remote.RemoteLaunch,
                              *,
                              timeout_s: float = 3.0
                              ) -> remote.RemoteLaunchSnapshot:
    deadline = time.time() + timeout_s
    snapshot = remote.snapshot_local_launch(launch)
    while time.time() < deadline and snapshot.pid is None:
        time.sleep(0.2)
        snapshot = remote.snapshot_local_launch(launch)
    return snapshot


def _detach_self(args: argparse.Namespace) -> int:
    repo_root = args.repo_root.resolve()
    tag = _launcher_tag(args)
    log_path = repo_root / "run_logs" / f"{tag}.log"
    pid_path = repo_root / "run_logs" / f"{tag}.pid"
    job_path = repo_root / "run_logs" / f"{tag}.job"
    dispatch_dir = repo_root / "run_logs" / "dispatch" / "internal_ci" / tag
    child_argv = [
        sys.executable,
        str(repo_root / "util" / "run_internal_ci.py"),
        *_strip_flag(sys.argv[1:], "--detach"),
    ]
    launch = remote.submit_local_command(
        repo_root=repo_root,
        dispatch_dir=dispatch_dir,
        command=child_argv,
        log_path=log_path,
        stage="launcher",
        phase_name="ci",
        env=os.environ.copy(),
    )
    snapshot = _wait_for_launch_snapshot(launch)
    job_path.write_text(f"{launch.job_id}\n", encoding="utf-8")
    if snapshot.pid is not None:
        pid_path.write_text(f"{snapshot.pid}\n", encoding="utf-8")
    print(f"[ci] detached launcher submitted: {launch.job_id}")
    print(f"[ci] log: {log_path}")
    if snapshot.pid is not None:
        print(f"[ci] pid: {snapshot.pid}")
    print(f"[ci] dispatch dir: {dispatch_dir}")
    return 0


def _run_subprocess(cmd: list[str], env: dict[str, str], cwd: Path) -> None:
    print(f"[ci] exec: {' '.join(cmd)}")
    subprocess.run(cmd, cwd=cwd, env=env, check=True)


def _status_path(repo_root: Path, flow: str, tech: str, case: str) -> Path:
    return repo_root / "run_logs" / "status" / f"{flow}__{tech}__{case}.json"


def _check_statuses(repo_root: Path, tasks: list[tuple[str, str]], flow: str) -> int:
    failures = 0
    for tech, case in tasks:
        status_path = _status_path(repo_root, flow, tech, case)
        if not status_path.exists():
            print(f"[ci] missing status file: {status_path}")
            failures += 1
            continue
        payload = json.loads(status_path.read_text(encoding="utf-8"))
        status = str(payload.get("status", "unknown"))
        phase = str(payload.get("phase", "unknown"))
        if status != "ok":
            print(
                f"[ci] task failed: {tech}/{case} status={status} phase={phase} "
                f"message={payload.get('message', '')}"
            )
            failures += 1
    return failures


def _sanitize_cadence_def_text(text: str) -> tuple[str, int]:
    pattern = re.compile(r"(?<=\s)VIRTUAL(?=\s+\()")
    sanitized, count = pattern.subn("", text)
    return sanitized, count


def _run_openroad_eval_on_cds_case(
    repo_root: Path, tech: str, case: str, flow_variant: str
) -> None:
    def_path = repo_root / "results" / tech / case / flow_variant / "5_route.def"
    if not def_path.exists():
        raise FileNotFoundError(f"missing Cadence route DEF for OpenROAD eval: {def_path}")

    original_def = def_path.read_text(encoding="utf-8")
    sanitized_def, virtual_count = _sanitize_cadence_def_text(original_def)

    try:
        if virtual_count:
            def_path.write_text(sanitized_def, encoding="utf-8")
            print(f"[ci] sanitized {virtual_count} VIRTUAL token(s) in {def_path}")
        cmd = [
            "bash",
            "test/common/run_stage.sh",
            tech,
            flow_variant,
            "openroad",
            case,
            "ord-final",
        ]
        _run_subprocess(cmd, env=os.environ.copy(), cwd=repo_root)
    finally:
        if virtual_count:
            def_path.write_text(original_def, encoding="utf-8")


def _run_openroad_eval_on_cds(
    repo_root: Path, tasks: list[tuple[str, str]], flow_variant: str, jobs: int
) -> int:
    failures = 0
    workers = max(1, min(len(tasks), jobs))
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as executor:
        future_map = {
            executor.submit(_run_openroad_eval_on_cds_case, repo_root, tech, case, flow_variant): (tech, case)
            for tech, case in tasks
        }
        for future in concurrent.futures.as_completed(future_map):
            tech, case = future_map[future]
            try:
                future.result()
                print(f"[research] cds-flow OpenROAD eval OK: {tech}/{case}")
            except Exception as exc:
                print(f"[research] cds-flow OpenROAD eval failed: {tech}/{case}: {exc}")
                failures += 1
    return failures


def main() -> int:
    args = parse_args()
    repo_root = args.repo_root.resolve()
    tasks = selected_cases(args)
    if not tasks:
        print("[ci] No tasks matched the requested filters.")
        return 2
    if not args.compare_only and check_references(args, tasks):
        return 1
    if args.detach:
        return _detach_self(args)
    if args.compare_only:
        return compare(args, tasks)

    base_env = os.environ.copy()
    runner = [sys.executable, str(repo_root / "run_experiments.py")]
    common_args = _common_runner_args(args)
    if args.openroad_only:
        common_args.append("--run-only")
    else:
        header_test = repo_root / "tests" / "unit" / "test_cadence_headers.py"
        _run_subprocess([sys.executable, str(header_test)], env=base_env, cwd=repo_root)
    if args.host_list:
        common_args.extend(["--host-list", *args.host_list])
        common_args.extend(["--max-jobs-per-host", str(args.max_jobs_per_host)])

    for flow, cases in tasks.items():
        env = base_env.copy()
        env["FLOW_VARIANT"] = flow_variant(args, flow)
        # The runner caches successful tasks by flow, tech and case, independent
        # of the variant. A cached status must not silently reuse an old report.
        before = {path: path.stat().st_mtime_ns for tech, case in cases
                  for _, path, _, research in evaluation_pairs(args, flow, tech, case)
                  if not research and path.is_file()}
        _run_subprocess(runner + ["--flow", flow] + common_args, env=env, cwd=repo_root)
        for tech, case in cases:
            for _, path, _, research in evaluation_pairs(args, flow, tech, case):
                if not research and path in before and path.is_file() and path.stat().st_mtime_ns == before[path]:
                    print(f"[ci] stale report {path}. Check cached status {_status_path(repo_root, flow, tech, case)} "
                          "or use --compare-only to review existing results.")
                    return 1
        status_failures = _check_statuses(repo_root, cases, flow)
        if status_failures:
            print(f"[ci] {flow} runner completed with {status_failures} failed task(s).")
            return 1

    if args.research_cds_openroad_eval and "cds" in tasks:
        research_failures = _run_openroad_eval_on_cds(
            repo_root, tasks["cds"], flow_variant(args, "cds"), args.jobs or 1
        )
        if research_failures:
            print(f"[research] cds-flow OpenROAD eval failed for {research_failures} task(s).")
    return compare(args, tasks)


if __name__ == "__main__":
    raise SystemExit(main())
