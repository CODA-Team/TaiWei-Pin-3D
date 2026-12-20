"""Normalize direct STA samples; the legacy evaluation JSON keeps its own WS convention."""

import json
import math


def number(raw):
    value = float(raw)
    # Unconstrained paths may return STA's infinity sentinel, scaled to UI units.
    return value if math.isfinite(value) and abs(value) < 1e30 else None


def build_metrics(sample, reports):
    timing = {"time_unit": sample["time_unit"]}
    for check in ("setup", "hold"):
        slack = number(sample[check + "_ws"])
        timing[check] = dict(worst_slack=slack, wns=None if slack is None else min(slack, 0.0),
                             tns=number(sample[check + "_tns"]),
                             violating_endpoints=int(sample[check + "_count"]))
    data = dict(timing=timing, parasitics_source=sample["rc"],
                elapsed_s=int(sample["elapsed_ms"]) / 1000, power_w=number(sample["power_w"]),
                erc={key: int(sample[key]) for key in ("max_slew", "max_cap", "max_fanout")})
    if sample["stage"] == "5_route":
        data["drc_errors"] = int(sample["drc"])
    if sample["stage"] == "6_final":
        # Use the just-published evaluation, including its DEF-only DRC policy.
        evaluation = json.loads((reports / "openroad_eval.json").read_text(encoding="utf-8"))
        for key, metric in {"drc_errors": "route__drc_errors", "hbt_count": "route__hb_via__count__phys",
                            "core_area_um2": "design__core__area", "macro_area_um2": "design__instance__area__macro",
                            "stdcell_area_um2": "design__instance__area__stdcell"}.items():
            data[key] = evaluation.get("finish__" + metric, {}).get("value")
    return data
