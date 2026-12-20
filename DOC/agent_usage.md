# Running TaiWei as an agent

Work from the **TaiWei-Pin-3D** checkout. Use this guide to inspect, run,
resume or compare a design. For code changes, read [Development](agent_development.md).
For an external executable, use [stage exchange](stage_exchange.md) before
considering a change to the flow.

## 1. Establish the starting point

- In a TaiWei checkout, inspect `git status -sb` and `git submodule status --recursive`
  at the top level. Record the parent and actual Pin-3D revisions. A leading
  `+` means the checkout differs from the pin. Preserve local work and report
  the difference. Do not update submodules to fix a missing command.
- Enter `TaiWei-Pin-3D/` and check its own status. Use the launchers and docs
  from that revision. If a requested target is absent, check the revision
  before porting commands from another branch.
- For a review, stop at inspection. For a run, check the site's compute rules,
  available resources and tool access. Keep licensed inputs, credentials,
  proprietary reports and machine-specific paths out of public changes.

Run in Bash on Linux. These commands inspect the public Nangate45 GCD example
without creating an experiment. Run the examples in one Bash session.

```bash
git status -sb
git rev-parse HEAD
source ./env.sh
command -v make tclsh python3
"$OPENROAD_EXE" -version
"$YOSYS_EXE" -V
bash test/common/run_stage.sh nangate45_3D inspect openroad gcd ord-show-config
```

Stop on a failed check. Source `env.sh` from the flow root because it uses
the current directory. Set `ORFS_DIR` or absolute executable overrides before
sourcing it. The [quick start](../README.md#quick-start) describes the layout.
The two configuration sections are intentional. Physical synthesis and
partitioning use `config2d.mk`, the 3D backend uses `config.mk`.

## 2. Choose the smallest run that answers the question

For existing work, set `platform`, `variant` and `design` to the requested run.
Check that the inputs are complete before choosing a command.

| Task | Entry point |
| --- | --- |
| Inspect existing DesignOpt inputs | `bash test/common/open_gui.sh "$platform" "$variant" "$design" ord-design-opt --input --check` |
| Run one target on its existing inputs | `bash test/common/run_stage.sh "$platform" "$variant" openroad "$design" ord-design-opt` |
| Resume at global routing from a completed `4_cts` | `START_FROM=ord-route-global bash test/openroad/ORD_3D_NEW_FLOW.sh "$platform" "$variant" openroad "$design"` |
| Compare routing options from one clock tree | [Fork the same CTS files into fresh variants](gcd.md#keep-the-clock-tree-fixed) |
| Change engines across placement or CTS | [Hybrid handoff](../test/common/run_hybrid.sh) runs only the listed targets |
| Replace a stage or insert an optimizer | [External tool contract](stage_exchange.md) uses separate source and destination variants |

**A fresh full launch clears that variant** in `results/`, `logs/`, `reports/`
and `objects/`. Use one writer per variant. Never reuse a baseline name for a
trial. For a new public smoke run, start from a clean environment and set
the core count within your allocation.

```bash
platform=nangate45_3D
design=gcd
variant="gcd_$(date -u +%Y%m%d_%H%M%S)_$$"
run="$platform/$design/$variant"
(
  set -e
  for root in results logs reports objects; do
    if [[ -e "$root/$run" || -L "$root/$run" ]]; then
      echo "Choose a fresh variant. Found $root/$run" >&2
      exit 1
    fi
  done
  unset START_FROM REUSE_2DPART_FROM_VARIANT SKIP_2D_PART
  export NUM_CORES=4
  bash test/openroad/ORD_3D_NEW_FLOW.sh "$platform" "$variant" openroad "$design"
)
```

Check the exit status before continuing. For batch OpenROAD runs, keep
`--run-only` on `run_experiments.py --flow ord` to avoid the separate Innovus
evaluation. Preview the selection with `--list`. Use [Cadence](cadence_3d_cooptimization_strategy.md)
only with the appropriate tools and licenses.

## 3. Recover without losing evidence

1. Find the first failing command in `logs/$run/`. Record the target, tool
   error and input checkpoint. After a disconnect, check the existing job
   before launching another copy.
2. A `results/$run/<stem>.incomplete` marker blocks use of that checkpoint.
   Keep it in place. Fix the cause and rerun the producer from valid inputs.
   An upstream rerun can invalidate downstream checkpoints even when old
   reports remain on disk.
3. Use the [stage map](openroad_3d_cooptimization_strategy.md#stage-map).
   A single target updates its own outputs. `START_FROM` reruns the named
   target **and** its successors. Omitting it after an import can erase the
   imported files. Use the resume command printed by the exchange tool.

## 4. Verify the result before reporting it

For the default native OpenROAD example, inspect these after a successful run.

```bash
test ! -e "results/$run/6_final.incomplete" &&
  cat "logs/$run/openroad_final_summary.txt" &&
  python3 -m json.tool "results/$run/6_final.manifest.json" &&
  python3 -m json.tool "reports/$run/6_final.metrics.json"
```

- Check `identity` (platform, design, variant, stage) and `producer`. Read
  [stage records](evaluation.md#stage-records) for coverage and reporting switches.
  Missing or null values mean unavailable. Never convert them to zero.
- Read `timing.time_unit` and signed `worst_slack` for setup and hold.
  `wns` clips positive slack to zero. Check TNS, violating endpoints,
  constraint coverage, DRC and electrical violations separately.
- At `5_route`, timing still uses global-route estimates. Claim extracted
  timing only when `parasitics_source` is `extracted_spef`. Keep partition
  cuts, cross-tier nets and physical HB vias [distinct](gcd.md#three-different-counts).
- For a comparison, [freeze the inputs](baselines.md#freeze-experiment-inputs),
  change one factor and rerun its consumers. Report the actual commands,
  revisions, variant, changed settings, report paths, units and limitations.
  Distinguish execution success, timing closure and functional equivalence.
