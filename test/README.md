# Test Script Guide

This directory contains the stable entry points for running, rerunning, evaluating, and inspecting 3D flow test cases.

Use these scripts as the public interface. Strategy documents under `DOC/` should describe behavior and architecture, but should not embed ad hoc runtime-artifact paths.

## Common Wrappers

### Run one full case

- `test/common/run_case.sh <ord|cds> <case_dir>`

Examples:

```bash
bash test/common/run_case.sh ord test/asap7_3D/ibex/ord
bash test/common/run_case.sh cds test/asap7_3D/ibex/cds
```

What it does:

- resolves the repo root from the case directory
- selects the correct launcher
- forwards `FLOW_VARIANT`, `USE_FLOW`, and other flow environment variables

### Inspect stage options

```bash
bash test/common/run_stage.sh asap7_3D review openroad bp_quad ord-show-config
```

This prints the 2D and 3D case settings, their sources and effective repair
switches. It leaves all experiment directories untouched. Use [the configuration
guide](../DOC/openroad_3d_cooptimization_strategy.md#configuration-and-overrides)
to choose where to set an override.

### Run one stage only

- `test/common/run_stage.sh <enablement> <flow_variant> <use_flow> <design_nickname> <make_target>`

Examples:

```bash
bash test/common/run_stage.sh asap7_3D ORD_CI openroad ibex ord-route
bash test/common/run_stage.sh asap7_3D cadence cadence ibex cds-route
```

Use this when:

- reproducing a bug at a single stage
- rerunning `cts`, `route`, `final`, or `restore` without launching the whole flow
- validating a local Tcl change quickly

### Run evaluation only

- `test/common/eval_case.sh <ord|cds> <case_dir>`

Examples:

```bash
bash test/common/eval_case.sh ord test/asap7_3D/ibex/ord
bash test/common/eval_case.sh cds test/asap7_3D/ibex/cds
```

Behavior:

- `ord` evaluation runs `cds-final`
- `cds` evaluation runs `cds-restore`

This asymmetric contract is the supported CI policy:

- `ord` means OpenROAD-origin results with native OpenROAD metrics plus Cadence `cds-final` eval
- `cds` means Cadence-origin results with native Cadence metrics plus Cadence `cds-restore` eval
- `cds -> ord-final` and `cds -> cds-final(defIn)` are research-only paths, not blocking CI

### Run internal CI regression

Both flow origins use Cadence during evaluation. Before submitting jobs, CI checks the
four-line notice at the top of Cadence Tcl files. Copy it from
[`innovus_3d_route.tcl`](../scripts_cadence/innovus_3d_route.tcl) when adding a script.
Run `python3 tests/unit/test_cadence_headers.py` to check the headers without EDA tools.
The `--compare-only` path skips this check.

- `python3 util/run_internal_ci.py <smoke|full>`

Examples:

```bash
python3 util/run_internal_ci.py smoke
python3 util/run_internal_ci.py full --jobs 6
python3 util/run_internal_ci.py smoke --flow ord
python3 util/run_internal_ci.py smoke --host-list hnode19 hnode21 --max-jobs-per-host 1
python3 util/run_internal_ci.py smoke --research-cds-openroad-eval
```

Behavior:

- runs supported contracts only by default:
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
- if a baseline JSON is missing, seeds it from the current run automatically

## OpenROAD Entry Points

### Full 3D OpenROAD flow

- `test/openroad/ORD_3D_NEW_FLOW.sh <enablement> <flow_variant> <use_flow> <design_nickname>`

Examples:

```bash
bash test/openroad/ORD_3D_NEW_FLOW.sh asap7_3D ORD_CI openroad ibex
bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D debug_variant openroad swerv_wrapper
```

The launcher uses `config2d.mk` through partitioning and `config.mk` from `ord-pre` onward. Both write into the same experiment directory. A new run clears the selected variant. `run_stage.sh` runs only the requested target. `START_FROM` runs that target and all later stages without cleaning.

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

The matrix varies `PIN3D_ALLOW_NET_FLOW` and uses the same partition for both arms. The source variant must exist for every selected case. Use `FLOW_VARIANT_BASE` to select the output prefix. The default experiment uses unsplit IO.

```bash
MATRIX_CASES=nangate45_3D:gcd REUSE_2DPART_FROM_VARIANT=example \
  MODE_MATRIX='allownet:on noallownet:off' bash test/openroad/ORD_3D_ALLOW_NET_MATRIX.sh
```

The comparison CSV is written to `reports/compare_allow_net/openroad_cmp.csv` by default.

## Inspect a checkpoint in the GUI

Use one command from the repository root. The Make target selects the viewer.
An `ord-*` target opens OpenROAD and a `cds-*` target opens Innovus.
Use the exact variant that produced the requested stage.

```bash
bash test/common/open_gui.sh <platform> <variant> <design> <target> [--input] [--check]
```

### 1. Check the files first

Replace `swerv_demo_01` with your variant. These examples assume a completed
[Swerv hybrid run](#swerv-wrapper-hybrid-flow).

```bash
bash test/common/open_gui.sh nangate45_3D swerv_demo_01 swerv_wrapper cds-design-opt --check
bash test/common/open_gui.sh nangate45_3D swerv_demo_01 swerv_wrapper ord-route-global --check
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

Open one view at a time to compare the input and output of Innovus preCTS
optimization, then inspect the global routes in OpenROAD.

```bash
bash test/common/open_gui.sh nangate45_3D swerv_demo_01 swerv_wrapper cds-design-opt --input
bash test/common/open_gui.sh nangate45_3D swerv_demo_01 swerv_wrapper cds-design-opt
bash test/common/open_gui.sh nangate45_3D swerv_demo_01 swerv_wrapper ord-route-global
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

## Swerv Wrapper hybrid flow

Load the Cadence tools and configure the OpenROAD installation in `env.sh` or
the environment. Run from the repository root with a new variant. The script
reserves its log directory and stops on the first failed stage.

```bash
NUM_CORES=16 bash experiment_scripts/HYBRID_SWERV.sh swerv_demo_01
```

For a Slurm cluster, submit from the same directory. Adjust the partition,
CPU count, memory and time to suit the cluster. The launcher uses
`SLURM_CPUS_PER_TASK` when set.

```bash
sbatch -p eda -N 1 -n 1 -c 16 --mem=24G --time=06:00:00 experiment_scripts/HYBRID_SWERV.sh swerv_demo_02
```

The first five targets use `designs/nangate45_3D/swerv_wrapper/config2d.mk`.
The remaining stages use `config.mk`. The target list is in
[HYBRID_SWERV.sh](../experiment_scripts/HYBRID_SWERV.sh). To repeat a single
stage, use `test/common/run_stage.sh` with the existing variant. To fork an
existing `3_legalize` checkpoint into a fresh placement/CTS experiment, run

```bash
bash test/common/run_hybrid.sh nangate45_3D swerv_wrapper swerv_demo_01 swerv_opt_01 cds-design-opt ord-cts ord-cts-post
```

The full experiment ends in `ord-final`. Check `6_finish.rpt` for both setup
and hold violations, `5_route_drc_count.txt` for routing DRC and
`openroad_eval.json` for logical cross-tier nets and physical HB vias. All
three files are under `reports/nangate45_3D/swerv_wrapper/<variant>/`.

## Cadence Entry Points

### Full 3D Cadence flow

- `test/commercial/CDS_3D_NEW_FLOW.sh <enablement> <flow_variant> <use_flow> <design_nickname>`

Examples:

```bash
bash test/commercial/CDS_3D_NEW_FLOW.sh asap7_3D cadence cadence ibex
bash test/commercial/CDS_3D_NEW_FLOW.sh asap7_nangate45_3D cadence_debug cadence swerv_wrapper
```

Useful environment variables mirror the OpenROAD launcher:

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

Only a fresh start cleans the selected variant. Use a new destination for hybrid runs.

### Allow-net comparison matrix

- `test/commercial/CDS_3D_ALLOW_NET_MATRIX.sh`

Compare Cadence optimization masks on the same design with `MODE_MATRIX="allownet:on noallownet:off"`. Each row uses the final report from its own variant.

## Per-Case Wrappers

Each design directory also contains tiny per-case wrappers such as:

- `test/asap7_3D/ibex/ord/run.sh`
- `test/asap7_3D/ibex/cds/run.sh`

These are convenient when:

- you already know the exact case directory
- you want a short command that plugs into `run_case.sh`
- you want to keep CI or regression scripts compact

## Example Workflows

### Fresh OpenROAD run

```bash
FLOW_VARIANT=ORD_CI bash test/asap7_3D/ibex/ord/run.sh
```

### Resume one OpenROAD stage

```bash
bash test/common/run_stage.sh asap7_3D ORD_CI openroad ibex ord-cts-post
```

### Fresh Cadence run

```bash
FLOW_VARIANT=cadence bash test/asap7_3D/ibex/cds/run.sh
```

### Re-extract final metrics only

```bash
bash test/common/run_stage.sh asap7_3D cadence cadence ibex cds-restore
```
