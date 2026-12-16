#!/usr/bin/env python3

from __future__ import annotations

import argparse
import json
import math
import re
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


COMPARE_BY_METRIC = {
    "finish__route__hb_via__count__phys": "<=",
    "finish__timing__setup__ws": ">=",
    "finish__timing__setup__worst_slack": ">=",
    "finish__timing__setup__tns": ">=",
    "finish__timing__setup__violations": "<=",
    "finish__timing__hold__ws": ">=",
    "finish__timing__hold__worst_slack": ">=",
    "finish__timing__hold__tns": ">=",
    "finish__timing__hold__violations": "<=",
    "finish__timing__unconstrained_endpoints": "<=",
    "finish__timing__unclocked_register_pins": "<=",
    "finish__route__wirelength": "<=",
    "finish__route__cross_tier_nets__all": "<=",
    "finish__route__inter_tier_nets": "<=",
    "finish__route__drc_errors": "<=",
    "finish__route__drc_errors_all_nets": "<=",
    "finish__route__connectivity_total": "<=",
    "finish__route__special_net_opens": "<=",
    "finish__design__instance__area__stdcell": "<=",
    "finish__design__core__area": "<=",
    "finish__design__instance__area__macro": "<=",
    "finish__power__total": "<=",
    "finish__fep__violations": "<=",
    "finish__erc__violations": "<=",
    "finish__erc__max_slew__violations": "<=",
    "finish__erc__max_cap__violations": "<=",
    "finish__erc__max_fanout__violations": "<=",
}

HOLD_OPENROAD_METRICS = (
    "finish__timing__hold__ws", "finish__timing__hold__tns",
    "finish__timing__hold__worst_slack",
)
COVERAGE_OPENROAD_METRICS = (
    "finish__timing__unconstrained_endpoints", "finish__timing__unclocked_register_pins",
)
INNOVUS_ONLY_METRICS = (
    "finish__route__drc_errors_all_nets", "finish__route__connectivity_total",
    "finish__route__special_net_opens",
)
REQUIRED_OPENROAD_METRICS = tuple(
    key for key in COMPARE_BY_METRIC
    if key not in HOLD_OPENROAD_METRICS + COVERAGE_OPENROAD_METRICS + INNOVUS_ONLY_METRICS
)
ERC_TYPES = ("slew", "cap", "fanout")


def metric_unit(key: str, time_unit: str, power_unit: str) -> str:
    if key.startswith("finish__timing__") and key.endswith(("__ws", "__worst_slack", "__tns")):
        return time_unit
    if key.startswith("finish__design__"):
        return "um^2"
    if key == "finish__route__wirelength":
        return "um"
    if key == "finish__power__total":
        return power_unit
    return "count"


def validate_openroad_payload(payload: dict[str, Any]) -> list[str]:
    """Validate the native metrics, independently of any regression thresholds."""
    if not isinstance(payload, dict) or not isinstance(payload.get("_meta"), dict):
        return ["missing OpenROAD metadata"]
    meta = payload["_meta"]
    if meta.get("tool") != "OpenROAD" or not isinstance(meta.get("units"), dict):
        return ["expected OpenROAD evaluator and per-metric units"]
    units = meta["units"]
    time_unit = units.get("finish__timing__setup__ws")
    errors = []
    if time_unit not in ("ns", "ps"):
        errors.append("unknown STA time unit (use --openroad-time-unit ns|ps for a verified archive)")
    if payload.get("_missing_metrics"):
        errors.append(f"incomplete report: {payload['_missing_metrics']}")
    if meta.get("missing_reports"):
        errors.append(f"missing report: {meta['missing_reports']}")
    if meta.get("report_conflicts"):
        errors.append(f"inconsistent summary and finish report: {meta['report_conflicts']}")
    required = REQUIRED_OPENROAD_METRICS
    legacy = meta.get("time_unit_source") == "--openroad-time-unit"
    for group in (HOLD_OPENROAD_METRICS, COVERAGE_OPENROAD_METRICS):
        if not legacy or any(k in payload for k in group):
            required += group
    values = {}
    for key in required:
        entry = payload.get(key)
        value = entry.get("value") if isinstance(entry, dict) else None
        if type(value) is not int and (type(value) is not float or not math.isfinite(value)):
            errors.append(f"{key}: missing or invalid number")
            continue
        if entry.get("compare") != COMPARE_BY_METRIC[key]:
            errors.append(f"{key}: invalid comparison direction")
        unit = metric_unit(key, time_unit, "W")
        if units.get(key) != unit:
            errors.append(f"{key}: expected unit {unit}")
        if unit == "count" and (type(value) is not int or value < 0):
            errors.append(f"{key}: expected a nonnegative integer")
        if unit in ("W", "um", "um^2") and value < 0:
            errors.append(f"{key}: expected a nonnegative value")
        if key.endswith(("__ws", "__tns")) and value > 0:
            errors.append(f"{key}: OpenROAD WNS and TNS cannot be positive")
        values[key] = value
    if errors:
        return errors
    if values["finish__fep__violations"] != values["finish__timing__setup__violations"]:
        errors.append("setup violation count disagrees with FEP")
    if values["finish__route__inter_tier_nets"] != values["finish__route__cross_tier_nets__all"]:
        errors.append("inconsistent crossing count aliases")
    erc_total = sum(values[f"finish__erc__max_{kind}__violations"] for kind in ERC_TYPES)
    if erc_total != values["finish__erc__violations"]:
        errors.append("ERC components disagree with total")
    return errors


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Extract OpenROAD/Innovus evaluation metrics into rules-base-like JSON files."
    )
    parser.add_argument("--openroad-log-dir", type=Path, help="OpenROAD log directory.")
    parser.add_argument("--openroad-report-dir", type=Path, help="OpenROAD report directory.")
    parser.add_argument("--openroad-result-dir", type=Path, help="OpenROAD result directory.")
    parser.add_argument("--openroad-output", type=Path, help="Output JSON path for OpenROAD.")
    parser.add_argument("--openroad-time-unit", choices=("ns", "ps"),
                        help="Verified STA unit for older reports lacking Time Unit.")
    parser.add_argument("--strict", action="store_true",
                        help="Require complete OpenROAD metrics before writing JSON.")
    parser.add_argument("--innovus-summary", type=Path, help="Innovus summary path (innovus_final_summary.txt).")
    parser.add_argument("--innovus-output", type=Path, help="Output JSON path for Innovus.")
    parser.add_argument(
        "--repo-root",
        type=Path,
        default=Path(__file__).resolve().parents[1],
        help="Repository root for path normalization.",
    )
    return parser.parse_args()


def read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8") if path.exists() else ""


def parse_scalar(raw: str | None) -> int | float | None:
    if raw is None:
        return None
    text = raw.strip()
    if text == "" or text.upper() == "N/A":
        return None
    try:
        if re.fullmatch(r"[+-]?\d+", text):
            return int(text)
        number = float(text)
        return number if math.isfinite(number) else None
    except ValueError:
        return None


def summary_values(text: str) -> dict[str, int | float | None]:
    """Match complete labels (e.g. Upper_Bottom vs Upper_Bottom_IO) once."""
    values = {}
    for raw in text.splitlines():
        fields = raw.strip().rsplit(None, 1)
        if len(fields) == 2:
            label, value = fields
            values[label] = parse_scalar(value) if label not in values else None
    return values


def extract_summary_label(summary_path: Path, label: str) -> int | float | None:
    return summary_values(read_text(summary_path)).get(label)


def route_counts(report_dir: Path, log_dir: Path) -> tuple[int | None, str | None, int | None]:
    """A DEF-only run must have a fresh clean DRT recheck to establish zero."""
    status = report_dir / "6_def_drc_status.txt"
    if status.is_file():
        report = report_dir / "6_def_drc.rpt"
        if read_text(status).strip() == "DRT clean" and report.is_file() and report.stat().st_size == 0:
            return 0, "drt::check_drc", None
        return None, status.name, None
    count_file = report_dir / "5_route_drc_count.txt"
    drc, source, vias = None, None, None
    if count_file.is_file():
        value = read_text(count_file).strip()
        if re.fullmatch(r"[0-9]+", value):
            drc, source = int(value), count_file.name
    route_log = log_dir / "5_2_route.log"
    if route_log.is_file():
        count, completed = None, False
        with route_log.open(encoding="utf-8", errors="replace") as fh:
            for line in fh:
                match = re.match(r"^\[INFO DRT-0199\]\s+Number of violations = ([0-9]+)\.", line)
                if not match:
                    match = re.match(r"^INFO\(OR\): detailed route DRC count=([0-9]+)$", line)
                if match:
                    count, completed = int(match[1]), False
                elif match := re.match(r"^Total number of vias = ([0-9]+)\.$", line):
                    vias, completed = int(match[1]), False
                elif re.match(r"^write_sdc\s+(\S*/)?5_route\.sdc\s*$", line):
                    completed = True
        if completed and count is not None and not count_file.is_file():
            drc, source = count, route_log.name
        if not completed:
            vias = None
    return drc, source, vias


def extract_first_match(path: Path, pattern: str) -> str | None:
    if not path.exists():
        return None
    match = re.search(pattern, path.read_text(encoding="utf-8"), re.M)
    return match.group(1) if match else None


def add_metric(
    payload: dict[str, Any], missing: list[str], key: str, value: int | float | None
) -> None:
    if value is None:
        missing.append(key)
        return
    payload[key] = {"value": value, "compare": COMPARE_BY_METRIC[key]}


def add_crossings(payload, missing, summary, stage_summary: Path | None = None) -> None:
    """Old 'All' totals also contain local IO. Only recover proven crossings."""
    count = None
    for label in ("Cross-Tier Nets", "Inter-Tier Nets", "Cross-Tier Nets (U/B bridge)"):
        count = summary.get(label)
        if count is not None:
            break
    if count is None:
        direct = summary.get("Upper_Bottom")
        with_io = summary.get("Upper_Bottom_IO")
        if type(direct) is int and type(with_io) is int and min(direct, with_io) >= 0:
            count = direct + with_io
    if count is None and stage_summary is not None:
        count = parse_scalar(extract_first_match(stage_summary, r"^inter_tier_nets\s+(\d+)$"))
    # Keep both published keys as aliases for readers of earlier evaluations.
    add_metric(payload, missing, "finish__route__cross_tier_nets__all", count)
    add_metric(payload, missing, "finish__route__inter_tier_nets", count)
    local = summary.get("Same-Tier IO Nets")
    if local is not None:
        payload["_meta"]["same_tier_io_nets"] = local


def build_openroad_payload(
    repo_root: Path, log_dir: Path, report_dir: Path, result_dir: Path,
    time_unit: str | None = None,
) -> dict[str, Any]:
    summary_path = log_dir / "openroad_final_summary.txt"
    # Older runs shared one filename. Only trust an identified OpenROAD report.
    if not summary_path.exists():
        legacy = log_dir / "final_summary.txt"
        if read_text(legacy).startswith("=== OpenROAD "):
            summary_path = legacy
    elif read_text(summary_path).startswith("=== Cadence "):
        raise ValueError(f"Expected OpenROAD summary, found Cadence report in {summary_path}")

    finish_rpt = report_dir / "6_finish.rpt"
    finish = read_text(finish_rpt)
    summary = summary_values(read_text(summary_path))
    # Older archives did not declare the STA UI unit. Require a confirmed
    # value from the caller rather than deducing it from the SPEF or process.
    declared = re.search(r"^Time Unit[ \t]+(\S+)[ \t]*$", finish, re.M)
    if declared:
        unit = re.sub(r"^1(?=[np]s$)", "", declared[1])
        if time_unit and unit != time_unit:
            raise ValueError(f"OpenROAD time unit {declared[1]} conflicts with {time_unit}")
        time_unit = unit if unit in ("ps", "ns") else "unknown"
        unit_source = finish_rpt.name
    else:
        unit_source = "--openroad-time-unit" if time_unit else "unknown"
        time_unit = time_unit or "unknown"

    drc, drc_source, vias = route_counts(report_dir, log_dir)
    meta = {
        "tool": "OpenROAD",
        "metrics_source": "OpenROAD",
        "summary_path": str(summary_path),
        "report_dir": str(report_dir),
        "result_dir": str(result_dir),
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "time_unit_source": unit_source,
        "drc_source": drc_source,
        "timing_source": str(finish_rpt) if finish else str(summary_path),
    }
    if vias is not None:
        meta["route_via_count"] = vias
        meta["route_via_source"] = "5_2_route.log"
    payload: dict[str, Any] = {"_meta": meta}
    missing: list[str] = []
    notes: list[str] = []
    conflicts: list[str] = []

    def read_finish(prefix: str, label: str) -> int | float | None:
        # When both exist, the STA report must support the summary. Never
        # use a stale summary to fill holes in an incomplete finish report.
        from_summary = summary.get(label)
        if not finish:
            return from_summary
        matches = re.findall(rf"^{re.escape(prefix)}[ \t]+(\S+)[ \t]*$", finish, re.M)
        value = parse_scalar(matches[0]) if len(matches) == 1 else None
        if from_summary is not None and value != from_summary:
            conflicts.append(label)
        return value

    missing_hold_timing = not (
        declared or re.search(r"^(?:wns|tns|worst slack) min\b", finish, re.M)
        or any(k in summary for k in ("Hold WNS", "Hold TNS", "Hold Worst Slack"))
    )
    for check, direction, label in (("setup", "max", ""), ("hold", "min", "Hold ")):
        key = f"finish__timing__{check}__"
        count_label = "FEP Violations" if check == "setup" else "Hold Violations"
        count = read_finish(check + " violation count", count_label)
        add_metric(payload, missing, key + "violations", count)
        if check == "setup":
            add_metric(payload, missing, "finish__fep__violations", count)
        elif missing_hold_timing:
            notes.append("Legacy report has no hold slack or TNS. Only the hold count can be compared.")
            continue
        add_metric(payload, missing, key + "ws", read_finish("wns " + direction, label + "WNS"))
        add_metric(payload, missing, key + "tns", read_finish("tns " + direction, label + "TNS"))
        add_metric(payload, missing, key + "worst_slack",
                   read_finish("worst slack " + direction, check.title() + " Worst Slack"))

    if declared or "unconstrained endpoint count " in finish or "unclocked register/latch pin count " in finish:
        add_metric(payload, missing, COVERAGE_OPENROAD_METRICS[0],
                   read_finish("unconstrained endpoint count", "Unconstrained Endpoints"))
        add_metric(payload, missing, COVERAGE_OPENROAD_METRICS[1],
                   read_finish("unclocked register/latch pin count", "Unclocked Register Pins"))
    else:
        notes.append("Timing coverage unknown. The archive has no check_setup counts.")

    erc = []
    for kind in ERC_TYPES:
        value = read_finish(f"max {kind} violation count", f"Max {kind.title()} Violations")
        add_metric(payload, missing, f"finish__erc__max_{kind}__violations", value)
        if type(value) is int:
            erc.append(value)
    erc_total = summary.get("ERC Total (sum)")
    if len(erc) == len(ERC_TYPES):
        if erc_total is not None and erc_total != sum(erc):
            conflicts.append("ERC Total (sum)")
        erc_total = sum(erc)
    add_metric(payload, missing, "finish__erc__violations", erc_total)

    # The first reported corner supplies Total, including primary input nets.
    # Keep group breakdowns and per-clock observations out of regression gates.
    corner = re.search(r"^Corner: (\S+)", finish, re.M)
    if corner:
        meta["power_corner"] = corner[1]
    total = re.search(r"^Total[ \t]+(\S+)[ \t]+(\S+)[ \t]+(\S+)[ \t]+(\S+)", finish, re.M)
    power = summary.get("Total Power")
    if total:
        values = [parse_scalar(raw) for raw in total.groups()]
        if power is not None and power != values[3]:
            conflicts.append("Total Power")
        power = values[3]
        if None not in values and "Group (W)" in finish:
            meta["power_components_W"] = dict(zip(("internal", "switching", "leakage"), values[:3]))
    elif finish:
        power = None
    add_metric(payload, missing, "finish__power__total", power)
    for check in ("setup", "hold"):
        skew = [parse_scalar(s) for s in re.findall(rf"^[ \t]*(\S+) {check} skew[ \t]*$", finish, re.M)]
        if skew and None not in skew:
            meta.setdefault("max_abs_clock_skew", {"unit": time_unit})[check] = max(map(abs, skew))

    add_metric(payload, missing, "finish__route__drc_errors", drc)
    for key, label in SUMMARY_METRICS.items():
        add_metric(payload, missing, key, summary.get(label))
    add_crossings(payload, missing, summary, log_dir / "cross_tier_nets.summary.rpt")
    meta["units"] = {k: metric_unit(k, time_unit, "W") for k in payload if k in COMPARE_BY_METRIC}
    if time_unit == "unknown":
        notes.append("Unknown STA time unit. For an archive, verify and supply --openroad-time-unit.")
    if drc is None:
        notes.append("No complete DRC count or verified clean DEF recheck. Marker reports may be capped.")
    if not finish:
        meta["missing_reports"] = [finish_rpt.name]
    if conflicts:
        meta["report_conflicts"] = conflicts
    if missing:
        payload["_missing_metrics"] = missing
    if notes:
        payload["_notes"] = notes
    return payload


SUMMARY_METRICS = {
    "finish__route__hb_via__count__phys": "HB VIA Count (Phys)",
    "finish__route__wirelength": "Wire Length",
    "finish__design__instance__area__stdcell": "StdCell Area",
    "finish__design__core__area": "Core Area",
    "finish__design__instance__area__macro": "Macro Area",
}


def build_innovus_payload(summary_path: Path) -> dict[str, Any]:
    # Explicit paths may refer to an archived report with the old filename.
    if not summary_path.is_file():
        raise FileNotFoundError(f"Missing Innovus summary: {summary_path}")
    if summary_path.name == "openroad_final_summary.txt" or read_text(summary_path).startswith("=== OpenROAD "):
        raise ValueError(f"Expected Innovus summary, found OpenROAD report in {summary_path}")

    summary = summary_values(read_text(summary_path))
    power_report = summary_path.with_name("power_Final.rpt")
    power_unit = extract_first_match(power_report, r"Power Units\s*=\s*1([munp]?W)\s*$") or "unknown"
    meta = {
        "tool": "Innovus",
        "metrics_source": "Innovus",
        "summary_path": str(summary_path),
        "power_unit_source": str(power_report) if power_unit != "unknown" else "unknown",
        "generated_at": datetime.now(timezone.utc).isoformat(),
    }
    payload: dict[str, Any] = {"_meta": meta}
    missing: list[str] = []
    labels = {
        **SUMMARY_METRICS,
        "finish__timing__setup__ws": "WNS (ns)",
        "finish__timing__setup__tns": "TNS (ns)",
        "finish__timing__setup__violations": "FEP Violations",
        "finish__route__drc_errors": "DRC Violations",
        "finish__route__connectivity_total": "Total (info created)",
        "finish__route__special_net_opens": "IMPVFC-200 (Special opens)",
        "finish__power__total": "Total Power",
        "finish__fep__violations": "FEP Violations",
        "finish__erc__violations": "ERC Total (sum)",
    }
    for kind in ERC_TYPES:
        labels[f"finish__erc__max_{kind}__violations"] = f"Max {kind.title()} Violations"
    for key, label in labels.items():
        add_metric(payload, missing, key, summary.get(label))
    add_crossings(payload, missing, summary)
    # Older summaries only reported signal DRC. Never infer the all-net count.
    drc_all = summary.get("DRC All Nets")
    if drc_all is not None:
        add_metric(payload, missing, "finish__route__drc_errors_all_nets", drc_all)
    meta["units"] = {k: metric_unit(k, "ns", power_unit) for k in payload if k in COMPARE_BY_METRIC}
    if missing:
        payload["_missing_metrics"] = missing
    return payload


def infer_innovus_output(summary_path: Path, explicit_output: Path | None) -> Path:
    if explicit_output is not None:
        return explicit_output
    parts = list(summary_path.parts)
    if "logs" in parts:
        idx = parts.index("logs")
        parts[idx] = "reports"
        return Path(*parts[:-1]) / "innovus_eval.json"
    return summary_path.with_name("innovus_eval.json")


def main() -> int:
    args = parse_args()
    repo_root = args.repo_root.resolve()

    if (args.openroad_log_dir or args.openroad_report_dir or args.openroad_result_dir
            or args.strict or args.openroad_time_unit):
        missing_args = [
            name
            for name, value in (
                ("--openroad-log-dir", args.openroad_log_dir),
                ("--openroad-report-dir", args.openroad_report_dir),
                ("--openroad-result-dir", args.openroad_result_dir),
            )
            if value is None
        ]
        if missing_args:
            raise SystemExit(f"OpenROAD extraction requires: {', '.join(missing_args)}")

        openroad_output = args.openroad_output or (args.openroad_report_dir / "openroad_eval.json")
        openroad_payload = build_openroad_payload(
            repo_root,
            args.openroad_log_dir.resolve(),
            args.openroad_report_dir.resolve(),
            args.openroad_result_dir.resolve(),
            time_unit=args.openroad_time_unit,
        )
        if args.strict:
            errors = validate_openroad_payload(openroad_payload)
            if errors:
                raise SystemExit("Incomplete OpenROAD evaluation: " + ", ".join(errors))
        openroad_output.parent.mkdir(parents=True, exist_ok=True)
        openroad_output.write_text(json.dumps(openroad_payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        print(f"[write] {openroad_output}")

    if args.innovus_summary:
        innovus_summary = args.innovus_summary.resolve()
        innovus_output = infer_innovus_output(innovus_summary, args.innovus_output)
        innovus_payload = build_innovus_payload(innovus_summary)
        innovus_output.parent.mkdir(parents=True, exist_ok=True)
        innovus_output.write_text(json.dumps(innovus_payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        print(f"[write] {innovus_output}")

    if not args.openroad_log_dir and not args.innovus_summary:
        raise SystemExit("Nothing to do. Provide OpenROAD directories and/or --innovus-summary.")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
