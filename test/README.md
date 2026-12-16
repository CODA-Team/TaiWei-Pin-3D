# Test Script Guide

Start with [GCD on Nangate45](../DOC/gcd.md). All commands run from the repository root. The full launcher takes **platform, variant, tool, design**. The single-stage wrapper adds a Make target. The GUI and hybrid wrappers infer the tool from the target.

Use a new variant for any run you want to keep. Fresh launches clean that variant in all four output directories. An isolated stage run overwrites its own outputs and leaves downstream results untouched. Regenerate the downstream stages before comparing final reports.

## Common Wrappers

### Run one full case

- `test/common/run_case.sh <ord|cds> <case_dir>`

```bash
FLOW_VARIANT=gcd_demo bash test/common/run_case.sh ord test/nangate45_3D/gcd/ord
FLOW_VARIANT=gcd_cds bash test/common/run_case.sh cds test/nangate45_3D/gcd/cds
```

The case directory determines the flow root, platform and design. Choose one of the two commands. Without `FLOW_VARIANT`, the wrappers use `openroad` and `cadence` respectively. Use the same name when evaluating the results.

### Inspect stage options

```bash
bash test/common/run_stage.sh nangate45_3D gcd_demo openroad gcd ord-show-config
```

This prints the 2D and 3D case settings, their sources and effective repair
switches. It leaves all experiment directories untouched. Use [the configuration
guide](../DOC/openroad_3d_cooptimization_strategy.md#configuration-and-overrides)
to choose where to set an override.

### Run one stage only

- `test/common/run_stage.sh <enablement> <flow_variant> <use_flow> <design_nickname> <make_target>`

```bash
bash test/common/run_stage.sh nangate45_3D gcd_demo openroad gcd ord-route
bash test/common/run_stage.sh nangate45_3D gcd_cds cadence gcd cds-route
```

Both commands require an existing `4_cts`. The grouped `ord-route` target runs global and detailed routing. `cds-route` uses the platform’s Innovus routing policy. Rerun the corresponding evaluation after either command.

`TIMING_DRIVEN_ROUTING=1` is the shared default. OpenROAD adds `-resistance_aware` to initial and incremental GRT. Innovus sets `-routeWithTimingDriven true` for signal routing. Set `TIMING_DRIVEN_ROUTING=0` on the wrapper command or in the case config to disable it. For older Cadence configurations, replace `CDS_ROUTE_TIMING_DRIVEN` with this shared name. The [GCD example](../DOC/gcd.md#keep-the-clock-tree-fixed) compares routing and repair independently.

### Run evaluation only

- `test/common/eval_case.sh <ord|cds> <case_dir>`

```bash
FLOW_VARIANT=gcd_demo bash test/common/eval_case.sh ord test/nangate45_3D/gcd/ord
FLOW_VARIANT=gcd_cds bash test/common/eval_case.sh cds test/nangate45_3D/gcd/cds
```

Both evaluations require Innovus. For OpenROAD alone, use `ord-final` on a routed OpenROAD variant.

- `ord` evaluation runs `cds-final`
- `cds` evaluation runs `cds-restore`

CI uses the following evaluation policy.

- `ord` means OpenROAD-origin results with native OpenROAD metrics plus Cadence `cds-final` eval
- `cds` means Cadence-origin results with native Cadence metrics plus Cadence `cds-restore` eval
- `cds -> ord-final` and `cds -> cds-final(defIn)` are research-only paths, not blocking CI

### Run internal CI regression

The default contracts for both flow origins use Cadence during evaluation. Before submitting jobs, CI checks the
four-line notice at the top of Cadence Tcl files. Copy it from
[`innovus_3d_route.tcl`](../scripts_cadence/innovus_3d_route.tcl) when adding a script.
Run `python3 tests/unit/test_cadence_headers.py` to check the headers without EDA tools.
The `--compare-only` and `--openroad-only` paths skip this check.

- `python3 util/run_internal_ci.py <smoke|full>`

The smoke preset uses GCD. Limit it to one platform and one worker for a first run. Use `--openroad-only` for the native open-source contract. Use `--flow ord` alone to include Innovus evaluation.

```bash
python3 util/run_internal_ci.py smoke --tech nangate45_3D --case gcd --jobs 1 --openroad-only
```

For both origins, use the default `--flow all`. Check the inputs before expanding to the `full` preset or using host dispatch.

```bash
python3 util/run_internal_ci.py --help
```

The default CI runner uses these conventions.

- Supported contracts
  - `ord` flow -> native OpenROAD metrics + Cadence `cds-final` eval
  - `cds` flow -> native Cadence metrics + Cadence `cds-restore` eval
- default CI variants are derived from `--variant-base`:
  - `ORD_CI__ord` means the `ord` flow-origin result directory for a given `tech/design`
  - `ORD_CI__cds` means the `cds` flow-origin result directory for the same `tech/design`
  - in practice, each `tech/design` can therefore have two CI handoff trees under `logs/`, `results/`, and `reports/`
- reuses `run_experiments.py` for the supported flow/eval path
- compares generated JSONs against baselines under:
  - supported `ord` baselines:
    - `designs/<tech>/<case>/ci/ord/openroad_eval.json`
    - `designs/<tech>/<case>/ci/ord/cadence_eval.json`
    - legacy fallback:
      - `designs/<tech>/<case>/openroad_eval.json`
      - `designs/<tech>/<case>/cadence_eval.json`
  - supported `cds` baseline:
    - `designs/<tech>/<case>/ci/cds/cadence_eval.json`
- if `--research-cds-openroad-eval` is enabled, it also compares against:
  - `designs/<tech>/<case>/ci/research/cds/openroad_eval.json`
- Missing references fail by default. Only `--seed-missing` can create a new reference. Read [baseline policy](../DOC/baselines.md) and [strict evaluation](../DOC/evaluation.md) before promotion.

## Portable stage regression

Use the [external stage guide](../DOC/stage_exchange.md) for a Python-only demo and a single-threaded GCD integration test. The latter checks every import, runs its first downstream target and compares the two routed views.

## OpenROAD Entry Points

### Full 3D OpenROAD flow

- `test/openroad/ORD_3D_NEW_FLOW.sh <enablement> <flow_variant> <use_flow> <design_nickname>`

```bash
NUM_CORES=4 bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D gcd_demo openroad gcd
```

A fresh launch uses `config2d.mk` through partitioning. Partitioning also loads the target library settings and maps the winning assignment. The 3D stages use `config.mk`. Only a mapping restart or partition reuse needs `ord-pre`. Both write into the same experiment directory. A new run clears the selected variant. `run_stage.sh` runs only the requested target. `START_FROM` runs that target and all later stages without cleaning.

```bash
# Generate one baseline, rerun the 2D optimizer alone, then continue at partitioning.
bash test/openroad/README.sh
bash test/common/run_stage.sh nangate45_3D example openroad gcd ord-2d-opt
START_FROM=ord-tier-partition bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D example openroad gcd

# Use the same partition in a separate run.
REUSE_2DPART_FROM_VARIANT=example SKIP_GRT_REPAIR=0 \
  bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D repair openroad gcd
```

See the [stage and option guide](../DOC/openroad_3d_cooptimization_strategy.md) for `*_ARGS`, IO feedback, image controls and checkpoint requirements. `bash run_ord.sh` lists the available batch jobs. Use `bash run_ord.sh --run-only --tech nangate45_3D --case gcd --jobs 1` to run one OpenROAD case without commercial evaluation. Supply a host list for distributed runs. See `bash run_ord.sh --help` for other options.

### Allow-net comparison matrix

The matrix varies `PIN3D_ALLOW_NET_FLOW` and uses the same partition for both arms. The source variant must exist for every selected case. Use `FLOW_VARIANT_BASE` to select the output prefix. Both arms use the same IO policy.

```bash
MATRIX_CASES=nangate45_3D:gcd REUSE_2DPART_FROM_VARIANT=example \
  MODE_MATRIX='allownet:on noallownet:off' bash test/openroad/ORD_3D_ALLOW_NET_MATRIX.sh
```

The comparison CSV is written to `reports/compare_allow_net/openroad_cmp.csv` by default.

## Inspect a checkpoint in the GUI

Use one command from the repository root. The Make target selects the viewer.
An `ord-*` target opens OpenROAD and a `cds-*` target opens Innovus.
Use the exact variant that produced the requested stage.

```text
bash test/common/open_gui.sh <platform> <variant> <design> <target> [--input] [--check]
```

### 1. Check the files first

Use the completed [OpenROAD example](../DOC/gcd.md) for these checks.

```bash
bash test/common/open_gui.sh nangate45_3D gcd_demo gcd ord-design-opt --input --check
bash test/common/open_gui.sh nangate45_3D gcd_demo gcd ord-design-opt --check
bash test/common/open_gui.sh nangate45_3D gcd_demo gcd ord-route-global --check
```

`--check` needs Bash and tclsh. It prints the case config, LEF selection and
checkpoint paths without starting a tool, taking a license or requiring X11.
A missing, empty or marked-incomplete checkpoint stops the command.
The output is selected by default. Add `--input` to inspect the preceding
design read by this stage. A missing output never selects the input silently.

### 2. Open the viewer

Use a graphical session on the compute host. Load the tool environment first.
Check that `xdpyinfo` can connect to your own `DISPLAY`. On a Slurm cluster
run inside an allocation with X11 access, for example

```bash
srun -p eda -N 1 -n 1 -c 4 --mem=12G --pty bash -i
echo "$DISPLAY"
xdpyinfo >/dev/null
```

If OpenROAD reports a GL driver failure on a remote desktop, try
`LIBGL_ALWAYS_SOFTWARE=1` for that command. If the X connection itself
fails, check the display owner and X11 authentication before launching.

Open one view at a time. Compare the input and output of DesignOpt, then inspect the routing congestion. After the [hybrid run](#gcd-hybrid-flow), use `gcd_cds_opt gcd cds-design-opt` in place of `gcd_demo gcd ord-design-opt` to inspect the Innovus result.

```bash
bash test/common/open_gui.sh nangate45_3D gcd_demo gcd ord-design-opt --input
bash test/common/open_gui.sh nangate45_3D gcd_demo gcd ord-design-opt
bash test/common/open_gui.sh nangate45_3D gcd_demo gcd ord-route-global
```

OpenROAD reads ODB or DEF and SDC. Innovus uses the selected stage's
`handoffs/` record for the native ENC database or matching DEF, Verilog and
SDC files. The viewer never invokes an implementation target, cleans a variant
or writes a new checkpoint. Innovus creates a separate session log under
`logs/<platform>/<design>/<variant>/`. Exit the viewer before releasing the
allocation. In Innovus type `resume` to release the startup script.

### 3. Choose a saved boundary

| Inspect | OpenROAD target | Innovus target |
| --- | --- | --- |
| 2D floorplan, IO, physical synthesis | `ord-floorplan`, `ord-io`, `ord-2d-opt` | `cds-floorplan`, `cds-io`, `cds-2d-opt` |
| 3D floorplan, IO | `ord-3d-floorplan`, `ord-3d-io` | `cds-3d-floorplan`, `cds-3d-io` |
| Upper and bottom macros | `ord-place-macro-upper`, `ord-place-macro-bottom` | `cds-place-macro-upper`, `cds-place-macro-bottom` |
| PDN | `ord-3d-pdn-only` | `cds-3d-pdn-only` |
| Placement | `ord-global-place`, `ord-legalize` | `cds-place-init`, `cds-global-place` |
| DesignOpt | `ord-design-opt` | `cds-design-opt` |
| Clock tree | `ord-cts`, `ord-cts-post` | `cds-cts`, `cds-cts-owner-tree`, `cds-cts-receive-opt`, `cds-cts-finalize` |
| Route | `ord-route-global`, `ord-route-detail` | `cds-route` or `cds-tiered-postroute-eco` |
| Evaluation | `ord-final` | `cds-final`, `cds-restore` |

OpenROAD initial placement runs inside GP and has stage images only.
Innovus global placement already includes legalization. Cadence evaluation
targets inspect the routed database they consumed. A physical input does
not exist before the first floorplan. For a failed Cadence stage that has
no published manifest, select its last completed predecessor.

Use this viewer for physical inspection. Signoff or extracted timing results
must come from the corresponding evaluation reports. Opening the GUI does
not replay optimization, SPEF extraction or the timing analysis sequence.

## GCD hybrid flow

Keep the OpenROAD baseline `gcd_demo` intact. The [hybrid launcher](common/run_hybrid.sh) takes **platform, design, source variant, destination variant, targets**. It checks the incoming checkpoint and runs only the named targets. Use a fresh destination and make Innovus available for the first command.

```bash
# Copy 3_legalize.{def,v,sdc}, then publish 3_place with Innovus.
bash test/common/run_hybrid.sh nangate45_3D gcd gcd_demo gcd_cds_opt cds-design-opt
bash test/common/open_gui.sh nangate45_3D gcd_cds_opt gcd cds-design-opt --check

# Continue with OpenROAD through routing and final reporting.
START_FROM=ord-cts bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D gcd_cds_opt openroad gcd
```

The [DesignOpt comparison](../DOC/gcd.md#compare-designopt) runs the same test with OpenROAD from the identical text checkpoint. Keep routing in a single tool. The separate [SweRV script](../experiment_scripts/HYBRID_SWERV.sh) has its own design and front end.

## Cadence Entry Points

### Full 3D Cadence flow

- `test/commercial/CDS_3D_NEW_FLOW.sh <enablement> <flow_variant> <use_flow> <design_nickname>`

```bash
NUM_CORES=4 bash test/commercial/CDS_3D_NEW_FLOW.sh nangate45_3D gcd_cds cadence gcd
```

The launcher accepts these environment settings.

- `NUM_CORES`
- `OUTER_ITERATIONS`
- `PIN3D_ALLOW_NET_FLOW`
- `SKIP_2D_PART`
- `START_FROM` and `STOP_AFTER` select an inclusive range of Make targets.

Check the resolved options first, then publish the placement checkpoint and switch tools.

```bash
bash test/common/run_stage.sh nangate45_3D cds_place cadence gcd cds-show-config
STOP_AFTER=cds-design-opt bash test/commercial/CDS_3D_NEW_FLOW.sh nangate45_3D cds_place cadence gcd
bash test/common/run_hybrid.sh nangate45_3D gcd cds_place hybrid_cts ord-cts ord-cts-post
```

A fresh start, including `START_FROM=cds-synth`, cleans the selected variant. Use a new destination for hybrid runs.

### Allow-net comparison matrix

- `test/commercial/CDS_3D_ALLOW_NET_MATRIX.sh`

Compare Cadence optimization masks on the same design with `MODE_MATRIX="allownet:on noallownet:off"`. Each row uses the final report from its own variant.

## Per-Case Wrappers

Case directories expose the same launchers through short wrappers.

- `test/nangate45_3D/gcd/ord/run.sh`
- `test/nangate45_3D/gcd/cds/run.sh`

Use these paths in scripts that already select a case directory.

## Example Workflows

### Fresh OpenROAD run

```bash
FLOW_VARIANT=gcd_demo bash test/nangate45_3D/gcd/ord/run.sh
```

### Resume one OpenROAD stage

```bash
bash test/common/run_stage.sh nangate45_3D gcd_demo openroad gcd ord-cts-post
```

### Fresh Cadence run

```bash
FLOW_VARIANT=gcd_cds bash test/nangate45_3D/gcd/cds/run.sh
```

### Re-extract final metrics only

```bash
bash test/common/run_stage.sh nangate45_3D gcd_cds cadence gcd cds-restore
```
