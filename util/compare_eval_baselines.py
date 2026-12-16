#!/usr/bin/env python3
"""Compare completed evaluations without running design tools or updating references by default."""

from __future__ import annotations

import argparse
import json
import math
import re
import sys
from collections import Counter
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from run_experiments import discover_available_tasks
from util.extract_eval_metrics import (
    COMPARE_BY_METRIC, COVERAGE_OPENROAD_METRICS, HOLD_OPENROAD_METRICS,
    metric_unit, validate_openroad_payload,
)


def parse_comparison_args(parser: argparse.ArgumentParser) -> argparse.Namespace:
    """Share task selection and baseline policy with run_internal_ci.py."""
    parser.add_argument("mode", nargs="?", choices=("smoke", "full"), default="smoke",
                        help="smoke defaults to gcd. full includes all matched cases.")
    parser.add_argument("--flow", choices=("ord", "cds", "all"),
                        help="Flow origin. Defaults to all, or ord with --openroad-only.")
    parser.add_argument("--openroad-only", action="store_true",
                        help="Use native OpenROAD reports only, without a Cadence evaluation.")
    parser.add_argument("--reference-variant", metavar="NAME",
                        help="Compare to another native OpenROAD variant. Implies --openroad-only.")
    parser.add_argument("--variant-base", default="ORD_CI",
                        help="Base for default <base>__ord and <base>__cds report variants.")
    parser.add_argument("--ord-flow-variant", help="Report variant for OpenROAD runs.")
    parser.add_argument("--cds-flow-variant", help="Report variant for Cadence runs.")
    parser.add_argument("--repo-root", type=Path, default=REPO_ROOT)
    parser.add_argument("--tech", action="append", default=[], help="Technology filter, repeatable.")
    parser.add_argument("--case", action="append", default=[], help="Design filter, repeatable.")
    parser.add_argument("--num-shards", type=int, default=1)
    parser.add_argument("--shard-index", type=int, default=0)
    parser.add_argument("--abs-tol", type=float, default=1e-9,
                        help="Absolute tolerance for metric comparisons (default 1e-9).")
    parser.add_argument("--research-cds-openroad-eval", action="store_true",
                        help="Report extra non-blocking OpenROAD evaluations of Cadence results.")
    policy = parser.add_mutually_exclusive_group()
    policy.add_argument("--seed-missing", action="store_true",
                        help="Explicitly initialize missing CI baselines from reviewed results.")
    policy.add_argument("--no-sync-missing", action="store_true",
                        help="Fail on missing baselines (default, retained for compatibility).")
    args = parser.parse_args()
    args.repo_root = args.repo_root.resolve()
    if not 0 <= args.shard_index < args.num_shards:
        parser.error("expected 0 <= --shard-index < --num-shards")
    if not math.isfinite(args.abs_tol) or args.abs_tol < 0:
        parser.error("--abs-tol must be finite and nonnegative")
    for name in (args.variant_base, args.ord_flow_variant, args.cds_flow_variant, args.reference_variant):
        if name is not None and not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.+-]*", name):
            parser.error(f"invalid variant {name!r}")
    if args.reference_variant:
        if args.seed_missing or args.reference_variant == flow_variant(args, "ord"):
            parser.error("use a distinct --reference-variant without --seed-missing")
        args.openroad_only = True
    if args.openroad_only:
        if args.flow not in (None, "ord") or args.research_cds_openroad_eval or args.cds_flow_variant:
            parser.error("--openroad-only requires the ord flow without Cadence options")
        args.flow = "ord"
    args.flow = args.flow or "all"
    return args


def selected_cases(args: argparse.Namespace) -> dict[str, list[tuple[str, str]]]:
    # The runner shards each flow separately. Some designs only have ord launchers.
    flows = ["ord", "cds"] if args.flow == "all" else [args.flow]
    cases = args.case or (["gcd"] if args.mode == "smoke" else [])
    tasks = discover_available_tasks(args.repo_root)
    selected = {}
    for flow in flows:
        matches = [(tech, case) for origin, tech, case in tasks
                   if flow == origin and (not args.tech or tech in args.tech)
                   and (not cases or case in cases)]
        shard = matches[args.shard_index::args.num_shards]
        if shard:
            selected[flow] = shard
    return selected


def flow_variant(args: argparse.Namespace, flow: str) -> str:
    return getattr(args, f"{flow}_flow_variant") or f"{args.variant_base}__{flow}"


# The frozen GCD files predate per-field units and hold counts. Only recognize
# that exact format, never arbitrary subsets that happen to be stored under gcd.
LEGACY_GCD_KEYS = {
    "finish__design__core__area", "finish__design__instance__area__macro",
    "finish__design__instance__area__stdcell", "finish__erc__violations",
    "finish__fep__violations", "finish__power__total", "finish__route__cross_tier_nets__all",
    "finish__route__drc_errors", "finish__route__hb_via__count__phys",
    "finish__timing__setup__tns", "finish__timing__setup__ws",
}


INNOVUS_KEYS = set(COMPARE_BY_METRIC).difference(HOLD_OPENROAD_METRICS, COVERAGE_OPENROAD_METRICS, {
    "finish__timing__setup__worst_slack", "finish__timing__hold__violations",
    "finish__route__drc_errors_all_nets",  # Only present in newer summaries.
})


def _read_report(path: Path, evaluator: str, *, allow_legacy: bool = False) -> dict:
    payload = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(payload, dict) or not isinstance(payload.get("_meta", {}), dict):
        raise ValueError("expected an evaluation JSON object")
    meta = payload.get("_meta", {})
    units = meta.get("units", {})
    if not isinstance(units, dict):
        raise ValueError("invalid unit metadata")
    metrics = {key: value for key, value in payload.items() if not key.startswith("_")}
    if not metrics:
        raise ValueError("empty evaluation")
    for key, entry in metrics.items():
        value = entry.get("value") if isinstance(entry, dict) else None
        if type(value) not in (int, float) or not math.isfinite(value):
            raise ValueError(f"{key}: expected a finite numeric value")
        if key not in COMPARE_BY_METRIC or entry.get("compare") != COMPARE_BY_METRIC[key]:
            raise ValueError(f"{key}: unknown metric or wrong comparison direction")
    if allow_legacy and payload.keys() == LEGACY_GCD_KEYS:
        return payload
    for key in metrics:
        if not isinstance(units.get(key), str) or units[key] in ("", "unknown"):
            raise ValueError(f"{key}: missing or unknown unit")
    if evaluator == "openroad":
        errors = validate_openroad_payload(payload)
        if errors:
            raise ValueError(", ".join(errors))
    else:
        if not INNOVUS_KEYS.issubset(metrics) or payload.get("_missing_metrics"):
            raise ValueError("incomplete Innovus evaluation")
        if meta.get("tool") != "Innovus":
            raise ValueError("expected an Innovus evaluation")
        power = units.get("finish__power__total")
        if power not in ("W", "mW", "uW", "nW", "pW"):
            raise ValueError(f"unrecognized Innovus power unit {power}")
        for key in metrics:
            if units[key] != metric_unit(key, "ns", power):
                raise ValueError(f"{key}: invalid Innovus unit")
    return payload


def _sanitized_baseline(payload: dict) -> dict:
    baseline = {k: {"value": v["value"], "compare": v["compare"]}
                for k, v in payload.items() if not k.startswith("_")}
    # Keep analysis units and evaluator identity, drop volatile host paths and timestamps.
    meta = payload.get("_meta", {})
    baseline["_meta"] = {k: meta[k] for k in ("tool", "units", "time_unit_source") if k in meta}
    return baseline


def _compare_metric_payloads(baseline_payload: dict, actual_payload: dict, abs_tol: float) -> list[str]:
    if not any(not k.startswith("_") for k in baseline_payload):
        return ["empty baseline"]
    failures = []
    base_units = baseline_payload.get("_meta", {}).get("units", {})
    current_units = actual_payload.get("_meta", {}).get("units", {})
    for key, ref in baseline_payload.items():
        if key.startswith("_"):
            continue
        if key not in actual_payload:
            failures.append(f"{key}: missing in current JSON")
            continue
        if base_units and base_units.get(key) != current_units.get(key):
            failures.append(f"{key}: unit mismatch ({base_units.get(key)} vs {current_units.get(key)})")
            continue
        actual = actual_payload[key]["value"]
        limit = ref["value"]
        op = ref["compare"]
        if math.isclose(actual, limit, rel_tol=0, abs_tol=abs_tol):
            continue
        if not ((op == "<=" and actual <= limit) or (op == ">=" and actual >= limit)):
            failures.append(f"{key}: current={actual} must satisfy {op} baseline={limit}")
    return failures


def evaluation_pairs(args: argparse.Namespace, flow: str, tech: str, case: str):
    report_root = args.repo_root / "reports" / tech / case
    run = report_root / flow_variant(args, flow)
    design = args.repo_root / "designs" / tech / case
    if flow == "ord":
        if args.reference_variant:
            ref = report_root / args.reference_variant / "openroad_eval.json"
            yield "openroad", run / "openroad_eval.json", ref, False
            return
        evaluators = ["openroad"] if args.openroad_only else ["openroad", "cadence"]
    else:
        evaluators = ["cadence", "openroad"] if args.research_cds_openroad_eval else ["cadence"]
    for evaluator in evaluators:
        research = flow == "cds" and evaluator == "openroad"
        ref_dir = design / "ci" / ("research" if research else "") / flow
        filename = f"{evaluator}_eval.json"
        ref = ref_dir / filename
        if flow == "ord" and not ref.exists() and (design / filename).is_file():
            ref = design / filename
        actual = run / filename
        if evaluator == "cadence":
            for name in ("innovus_eval.json", "cadence_eval.json", "innovus_on_openroad_eval.json"):
                if (run / name).is_file():
                    actual = run / name
                    break
        yield evaluator, actual, ref, research


def _require_complete(root: Path, report: Path):
    """A failed upstream retry invalidates any remaining report in this variant."""
    results = root / "results" / report.parent.relative_to(root / "reports")
    for stem in ("5_route", "6_final"):
        marker = results / f"{stem}.incomplete"
        if marker.exists():
            raise ValueError(f"incomplete checkpoint: {marker}")


def _reference(args, flow, case, evaluator, actual, ref):
    if args.reference_variant:
        _require_complete(args.repo_root, ref)
    if not ref.exists() and args.seed_missing:
        return None
    if not ref.is_file():
        raise ValueError("missing baseline JSON")
    if actual.exists() and ref.samefile(actual):
        raise ValueError("candidate and reference refer to the same file")
    legacy = case == "gcd" and flow == "ord" and not args.reference_variant
    return _read_report(ref, evaluator, allow_legacy=legacy)


def check_references(args: argparse.Namespace, tasks: dict[str, list[tuple[str, str]]]) -> int:
    """Guard expensive CI runs and protect existing reference files before cleanup."""
    for flow, cases in tasks.items():
        for tech, case in cases:
            for evaluator, actual, ref, research in evaluation_pairs(args, flow, tech, case):
                if research:
                    continue
                try:
                    _reference(args, flow, case, evaluator, actual, ref)
                except (OSError, ValueError, OverflowError) as exc:
                    print(f"[ci] invalid reference {ref}: {exc}")
                    return 1
    return 0


def compare(args: argparse.Namespace, tasks: dict[str, list[tuple[str, str]]]) -> int:
    counts = Counter()
    seeds = []
    for flow, cases in tasks.items():
        for tech, case in cases:
            for evaluator, actual, ref, research in evaluation_pairs(args, flow, tech, case):
                prefix = "research_" if research else ""
                label = f"{tech}/{case} flow={flow} eval={evaluator}"
                try:
                    if not actual.is_file():
                        raise ValueError(f"missing current JSON {actual}")
                    baseline = _reference(args, flow, case, evaluator, actual, ref)
                    _require_complete(args.repo_root, actual)
                    payload = _read_report(actual, evaluator)
                    if baseline is None:
                        if evaluator == "openroad" and HOLD_OPENROAD_METRICS[0] not in payload:
                            raise ValueError("cannot seed a baseline without complete hold timing")
                        if evaluator == "openroad" and COVERAGE_OPENROAD_METRICS[0] not in payload:
                            raise ValueError("cannot seed a baseline without check_setup coverage")
                        seeds.append((ref, payload, prefix))
                        continue
                    errors = _compare_metric_payloads(baseline, payload, args.abs_tol)
                    if "_meta" not in baseline:
                        print(f"[warn] {label}: legacy GCD limits have reduced coverage and no units")
                    if evaluator == "openroad" and COVERAGE_OPENROAD_METRICS[0] not in baseline:
                        print(f"[warn] {label}: reduced coverage, no check_setup counts in reference")
                    if evaluator == "openroad" and HOLD_OPENROAD_METRICS[0] not in baseline:
                        print(f"[warn] {label}: reduced coverage, no hold slack or TNS in reference")
                        hold = "finish__timing__hold__violations"
                        if baseline.get(hold, {}).get("value", 0) or payload[hold]["value"]:
                            errors.append("legacy comparisons require zero hold violations")
                    if errors:
                        raise ValueError("\n  - ".join(errors))
                except (OSError, ValueError, OverflowError) as exc:
                    counts[prefix + "failed"] += 1
                    print(f"[{prefix}fail] {label} current={actual} reference={ref}\n  - {exc}")
                else:
                    counts[prefix + "ok"] += 1
                    print(f"[{prefix}ok] {label} matches {ref}")

    # No partial promotion on validation failures. An existing reference is never replaced.
    if args.seed_missing and not counts["failed"]:
        for ref, payload, prefix in seeds:
            try:
                ref.parent.mkdir(parents=True, exist_ok=True)
                data = json.dumps(_sanitized_baseline(payload), indent=2, sort_keys=True, allow_nan=False)
                with ref.open("x", encoding="utf-8") as out:
                    out.write(data + "\n")
                counts[prefix + "seeded"] += 1
                print(f"[{prefix}seed] initialized {ref}")
            except (OSError, ValueError) as exc:
                counts[prefix + "failed"] += 1
                print(f"[{prefix}fail] cannot initialize {ref}: {exc}")

    print("[summary]", " ".join(f"{key}={counts[key]}" for key in (
        "ok", "seeded", "failed", "research_ok", "research_seeded", "research_failed")))
    return 1 if counts["failed"] else 0


def main() -> int:
    args = parse_comparison_args(argparse.ArgumentParser(description=__doc__))
    tasks = selected_cases(args)
    if not tasks:
        print("[compare] No tasks matched the requested filters.")
        return 2
    return compare(args, tasks)


if __name__ == "__main__":
    raise SystemExit(main())
