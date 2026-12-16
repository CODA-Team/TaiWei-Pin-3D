# Final evaluation

Use a fresh variant for each candidate. Keep the platform, evaluator, clock and
IO constraints, RC model, power activity and downstream stages fixed. See the
[RC policy](RC-evaluation-policy.md), [stage exchange](stage_exchange.md) and
[baseline comparison](baselines.md) guides. The results are research metrics.
They do not certify signoff or functional equivalence.

## Re-extract an existing run

From the flow root, use the same relative case path for all three directories.
This command reads existing reports and writes JSON without running an EDA tool.
Choose a new output file when inspecting an archive.

```bash
case_path=nangate45_3D/swerv_wrapper/candidate
python3 util/extract_eval_metrics.py --strict \
  --openroad-log-dir "logs/$case_path" \
  --openroad-report-dir "reports/$case_path" \
  --openroad-result-dir "results/$case_path" \
  --openroad-output "reports/$case_path/openroad_eval.json"
```

Normal extraction permits partial results for diagnosis. Check
`_missing_metrics`, `_notes`, `_meta.missing_reports` and
`_meta.report_conflicts`. The optional `--strict` flag validates the OpenROAD
report before writing. A failed check leaves any previous output untouched.
Always check the exit status. Complete reports may contain violations.
[Compare against a reference](baselines.md) to check for regressions.

An archived `6_finish.rpt` may lack a `Time Unit` line. Verify the effective
STA unit for that run before adding `--openroad-time-unit ns` or
`--openroad-time-unit ps`. The SPEF header alone cannot establish that unit.
If the archive lacks the entire hold slack and TNS group, extraction records
the reduced coverage and still requires the hold endpoint count in strict mode.
An archive may also lack both timing coverage checks. Missing individual
fields fail validation. These archives cannot seed new limits.

## Metric definitions

Each top-level metric keeps its numeric `value` and comparison direction
`compare`. The unit for each key is in `_meta.units`. The evaluator and
report paths are in `_meta`. Values keep native units.

| OpenROAD metric after the `finish__` prefix | Source and meaning |
| --- | --- |
| `timing__{setup,hold}__ws` | Native WNS, clipped at zero. The legacy setup key retains its original meaning. |
| `timing__{setup,hold}__worst_slack` | Signed worst slack, including positive margin. |
| `timing__{setup,hold}__tns` | Total negative slack. Setup uses max paths and hold uses min paths. |
| `timing__{setup,hold}__violations` | Violating endpoints from OpenSTA. `fep__violations` aliases the setup count. A rounded WNS of zero cannot establish a clean count. |
| `timing__unconstrained_endpoints` | OpenSTA `check_setup -unconstrained_endpoints` count for the active mode. |
| `timing__unclocked_register_pins` | OpenSTA `check_setup -no_clock` count of unclocked register and latch pins. Several pins may belong to one register. |
| `erc__max_{slew,cap,fanout}__violations` | Native check counts. `erc__violations` sums all three, so a pin may contribute to several checks. |
| `route__wirelength` | Sum of detailed-route net lengths in µm, recorded in the final summary. |
| `route__drc_errors` | Native `5_route_drc_count.txt`, the final count in a completed legacy `5_2_route.log`, or a verified clean DEF recheck. |
| `route__inter_tier_nets` | Logical crossings. `route__cross_tier_nets__all` is an alias. The physical `route__hb_via__count__phys` includes special wires. |
| `design__*` and `power__total` | Areas in µm² and first-corner power in W, including input-net switching. |

The final OpenROAD report records setup and hold timing with six fractional
digits in the STA UI unit. When available, `_meta.max_abs_clock_skew` gives the
largest absolute reported skew across clock domains for each check.
`_meta.power_corner` and `_meta.power_components_W` describe the first power
table. When a completed native router log exists, `_meta.route_via_count`
records the final router via total separately from physical HB vias. These
diagnostics do not set regression limits.

A clean `check_setup` call records zero for its check. A failed command or
unrecognized warning produces `N/A` and fails strict validation on new runs.
Review nonzero counts and the constraints before accepting timing results.

**External routing** can supply a routed DEF, Verilog and SDC with no native
OpenROAD DRC count. When loading the DEF, `ord-final` runs a fresh
`drt::check_drc` if available with a regular `GCELLGRID`. A completed check
with a DRT marker category, zero database markers and an empty marker report
records zero. Look for `_meta.drc_source = drt::check_drc` and
`6_def_drc_status.txt`. Unavailable checks and positive marker counts leave
the exact DRC count unknown and fail strict evaluation. Inspect
`6_def_drc.rpt` for violations. The marker list may be capped. Keep the
router's original DRC evidence separately. This recheck uses OpenROAD's
model and does not constitute foundry signoff.

## Innovus

```bash
python3 util/extract_eval_metrics.py \
  --innovus-summary "logs/$case_path/innovus_final_summary.txt" \
  --innovus-output "reports/$case_path/innovus_eval.json"
```

The Innovus summary supplies setup WNS and TNS in ns. Its WNS can be positive.
FEP counts come from the setup path collection. This summary has no hold
results. Keep `power_Final.rpt` next to the summary so the extractor can read
its `Power Units` declaration. An unavailable unit is recorded as `unknown`.
Signal-only DRC and all-net DRC remain separate. Compare each tool against
its own reference, including when both tools read the same routed design.
