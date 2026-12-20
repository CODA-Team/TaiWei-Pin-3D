# Developing TaiWei-Pin-3D as an agent

Start with [the checkout and environment checks](agent_usage.md#1-establish-the-starting-point).
Identify the last unchanged checkpoint, the behavior to change and the first
consumer that must observe it. Keep unrelated defaults and user edits intact.

## Choose where the change belongs

| Request | Start here |
| --- | --- |
| Tune one design | Inspect `ord-show-config` or `cds-show-config`, then edit the case's `config2d.mk` or `config.mk` |
| Test a standalone algorithm | [Replace or extend a stage](stage_exchange.md) in a fresh variant |
| Change an existing physical operation | Trace the Bash stage list → [Make target](../Makefile) → main Tcl → first downstream reader |
| Add an in-process OpenROAD command | Follow the [native stage guide](openroad_developer_guide.md) and check the installed binary exposes the command |
| Change reporting | Trace [report_metrics.tcl](../scripts_openroad/report_metrics.tcl), [stage metrics](../util/stage_metrics.py) and the [evaluation contract](evaluation.md) |

**Example.** To refine a completed clock tree, use `external-after AFTER=cts`.
To build the entire tree yourself, use `external-cts`. The native `ord-cts`
builds the owner tree only. `ord-cts-post` finishes the receiving tier.

- Check [the boundary definitions](../util/handoff_stages.py) for the exact
  input, output and resume target. For insertion, `geometry` preserves masters
  and connectivity. Use `EDIT_MODE=netlist` for resizing or buffer insertion
  and return both DEF and Verilog. Preserve the supplied SDC.
- Verify the exchange receipt and the next stage's input log. Structural and
  physical checks do not prove equivalence. Request a suitable [logic check](stage_exchange.md#logic-equivalence)
  for netlist changes and state its coverage. An imported checkpoint has no
  new native timing measurement until a reporting stage runs.

## Make the stage readable in one file

1. **Bash orders stages.** Use the [OpenROAD launcher](../test/openroad/ORD_3D_NEW_FLOW.sh)
   or [Cadence launcher](../test/commercial/CDS_3D_NEW_FLOW.sh). Preserve
   single-target and resume behavior. Check [flow_env.sh](../test/common/flow_env.sh)
   for configuration choice and propagation of command-line overrides.
2. **Make owns stage boundaries.** Keep a named target for each independently
   runnable step. If adding a default step, align the aggregate target, launcher,
   checkpoint invalidation, GUI lookup and stage map. Reuse existing targets
   for options that only change one tool invocation.
3. **The main Tcl shows the algorithm.** Put purpose, inputs, outputs, tier
   order and option semantics in the header. Show sources, file paths, load,
   command options, passes, checks, reports and writes in execution order.
   Keep the stage-specific pass near its caller. Extract shared calculations
   and view handling into helpers. Avoid a single multi-stage switch or a
   helper that hides all reads, writes and passes.
4. **Keep options explicit.** Use named flags, Tcl lists and `{*}` expansion.
   Use `get_env_args` and `log_cmd` in OpenROAD so logs show the executed
   command. Document whether an argument list appends to or replaces defaults.
   Preserve solver defaults unless the task calls for a change. Use the
   existing `SKIP_*_REPAIR` convention (`1` skips, `0` follows normal policy).
5. **Keep configuration local.** Design tuning belongs in `designs/`. Reusable
   layer, site and library choices belong in `platforms/`. No private PDK
   paths, hard-coded case exceptions or host names in shared scripts.
   Preserve the required [Cadence notice](../tests/unit/test_cadence_headers.py).

Use [global placement](../scripts_openroad/global_place_3d.tcl) and
[legalization](../scripts_openroad/legalize_3d.tcl) as examples. Comments
should explain why a constraint, ordering or exception is necessary.

## Protect the physical design and its evidence

- For die-local OpenROAD operations use [tier views](../scripts_openroad/tier_view.tcl).
  Check active rows, halos, blockages, fixed macros and netlist permissions.
  Restore temporary COVER views, locks and placement state before publishing.
  Inspect each die separately. Projected overlap across dies can be valid.
- Respect each engine's [handoff boundaries](../test/common/run_hybrid.sh).
  Keep OpenROAD GP and legalization together for hybrid exchange. Innovus
  global placement publishes `3_legalize`. A GRT ODB carries routing state
  that a DEF alone cannot reproduce. Re-extract after changing routed geometry.
- Capture a tier image after its pass when enabled. Use the existing metrics
  routine at the completed reporting point. Keep detailed diagnostics optional.
  Preserve the [RC source and units](evaluation.md#stage-records) and the
  distinction between an estimated and an extracted result.
- Follow the existing Make completion protocol. Mark work in progress,
  invalidate dependent records, check outputs and publish records before
  clearing the marker. On failure propagate the error and keep the marker.
  Never clear one manually to make a test pass.

## Verify in proportion to the change

Run from the flow root. Pick the relevant checks. For example, for a change
to checkpoint publication or exchange, start with these focused tests.

```bash
git diff --check
python3 -m unittest discover -s tests/unit -p 'test_stage_records.py'
python3 -m unittest discover -s tests/unit -p 'test_stage_exchange.py'
```

| Change | Evidence to collect |
| --- | --- |
| Documentation only | Check links, commands and syntax. Skip physical runs. |
| Option or launcher | Inspect effective defaults and an override, then verify the logged invocation. |
| Stage or handoff | Test valid and rejected input. Check the next reader, a failed retry and resume. For an adapter, start with the [copy example](stage_exchange.md#run-designopt-on-gcd). |
| Macro, row or blockage logic | Add a case with macros on both dies. GCD cannot exercise this behavior. Check fixed positions and orientations per die. |
| Algorithm or QoR claim | Use matched inputs and downstream settings. Compare after routing and extraction, including timing, area, power, DRC and ERC. Report regressions and untested cases. |

Review the diff in the repository that owns the change. Keep generated
results and local instructions out of commits. Updating the parent's submodule
pin is a separate change. Report what ran, what passed, what remains untested
and where the evidence lives.
