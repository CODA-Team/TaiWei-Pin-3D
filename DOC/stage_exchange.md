# Replace one 3D stage

Use `make external-<stage>` for a local executable. Choose a completed
`SOURCE_VARIANT` and an unused `FLOW_VARIANT`. TaiWei checks the tool's files
and publishes a full DEF, Verilog and SDC checkpoint together. You decide when
to start the next stage.

## Run DesignOpt on GCD

Run from the flow root after [Quick start](../README.md#quick-start).
The example checks the interface by copying the legalized placement and
netlist. It does not optimize the design.

```bash
source ./env.sh
make external-design-opt DESIGN_CONFIG=designs/nangate45_3D/gcd/config.mk \
  SOURCE_VARIANT=gcd_demo FLOW_VARIANT=gcd_trial \
  EXTERNAL_TOOL=./util/example_design_opt.py \
  EQUIVALENCE_SCRIPT=util/yosys_equivalence.py
```

1. TaiWei reads `results/nangate45_3D/gcd/gcd_demo/3_legalize.{def,v,sdc}`.
2. The executable writes `3_place.def` and `3_place.v`. TaiWei carries the
   original SDC forward and checks the three files together.
3. Inspect `results/nangate45_3D/gcd/gcd_trial/3_place.{def,v,sdc}`.
   To continue through routing and evaluation, use the printed command.

```bash
START_FROM=ord-cts bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D gcd_trial openroad gcd
```

Keep `START_FROM` set. A full restart clears the destination variant.
For a comparison, [freeze the inputs](baselines.md#freeze-experiment-inputs)
and use the same downstream settings for both runs.

## Write an adapter

`EXTERNAL_TOOL` names one executable. Use an executable shell script to pass
tool-specific arguments. For example, save the following template as
`my_opt.sh` and replace the program and flags with your own.

```bash
#!/usr/bin/env bash
set -euo pipefail

./my_optimizer \
  --def "$DEF_IN" --verilog "$V_IN" --sdc "$SDC_IN" \
  --lef-list "$LEF_FILES" --lib-list "$LIB_FILES" \
  --out-def "$DEF_OUT" --out-verilog "$V_OUT"
```

Run `chmod +x my_opt.sh`, then repeat the GCD command with
`EXTERNAL_TOOL=./my_opt.sh` and a fresh `FLOW_VARIANT`.

| Environment | How to use it |
| --- | --- |
| `DEF_IN`, `V_IN`, `SDC_IN` | Absolute paths to input copies. Leave all three unchanged. |
| `DEF_OUT` | Write the connected DEF here for every stage. |
| `V_OUT` | Write a matching structural netlist when required below. |
| `TECH_LEF`, `LEF_FILES`, `LIB_FILES` | Make supplies the case's technology LEF, full LEF list and Liberty list. The lists are space-separated. |

TaiWei always uses the original timing constraints. Omit the output SDC.
An adapter that supplies an SDC must match the input byte for byte.
If you omit Verilog, the returned DEF must agree with the input netlist,
including instance names, masters and pin connections. A changed routed
netlist requires a matching `5_route.v`.

Make runs structural and physical checks. Set `EQUIVALENCE_SCRIPT` to
require a logic proof for a netlist-changing tool. Without it the receipt
reports `not_run`. See [validation](#choose-validation-for-your-experiment)
for the supplied checker's limits.

## Pick a boundary

Use the name in the first column after `make external-` or with `--stage`.
Each source and published stem has `.def`, `.v` and `.sdc` files.
The middle column lists the minimum files the tool must write.

| Stage | Read stem | Tool writes | Published stem | Resume at |
| --- | --- | --- | --- | --- |
| `io-place` | `2_3_floorplan_3d` | DEF | `2_4_floorplan_io` | `ord-place-macro-upper` |
| `macro-upper` | `2_4_floorplan_io` | DEF | `2_5_place_macro_upper` | `ord-place-macro-bottom` |
| `macro-bottom` | `2_5_place_macro_upper` | DEF | `2_5_place_macro_bottom` | `ord-3d-pdn-only` |
| `macro-place` | `2_4_floorplan_io` | DEF | `2_5_place_macro_bottom` | `ord-3d-pdn-only` |
| `pdn` | `2_5_place_macro_bottom` | DEF | `2_floorplan` | `ord-global-place` |
| `global-place` | `2_floorplan` | DEF | `3_global_place` | `ord-legalize` |
| `legalize` | `3_global_place` | DEF | `3_legalize` | `ord-design-opt` |
| `placement` | `2_floorplan` | DEF | `3_legalize` | `ord-design-opt` |
| `design-opt` | `3_legalize` | DEF + Verilog | `3_place` | `ord-cts` |
| `cts-owner` | `3_place` | DEF + Verilog | `4_0_cts` | `ord-cts-post` |
| `cts-post` | `4_0_cts` | DEF + Verilog | `4_cts` | `ord-route-global` |
| `cts` | `3_place` | DEF + Verilog | `4_cts` | `ord-route-global` |
| `route` | `4_cts` | DEF, plus Verilog for a changed netlist | `5_route` | `ord-final` |

`macro-place` covers both dies. `placement` includes legalization. Use
`global-place` if TaiWei should legalize the result. `cts` covers both clock
steps. `route` includes global and detailed routing because the native
intermediate step also uses route guides.

The first input follows partitioning, mapping and 3D outline creation.
Supply any specific partition policy separately for external IO placement.
An older ODB-only run needs a text export from the producing stage.
ODB and ENC remain local to the native tools.

## Check files and diagnose failures

Make saves the exchange under
`objects/<platform>/<design>/.exchange/<FLOW_VARIANT>/`. Inspect `tool.log`
for the executable's output, `input/` for the source copy and `output/` for
the exact files the tool returned. Keep scratch files and logs outside these
two directories. Extra entries, empty files and symlinks are rejected.

The receipt `<FLOW_VARIANT>.receipt.json` records the published hashes,
`checks.inherited_files`, the checks performed and the resume target.
A nonzero tool exit leaves `run.incomplete` and prevents import. Choose a
fresh variant for a retry. Only run trusted executables and trusted input
SDC, since the executable inherits the caller's environment and OpenROAD
evaluates SDC as Tcl.

## File requirements

- Preserve the DEF top name, rectangular `DIEAREA`, database units, port
  names and directions, fixed components, supply nets and routed supply
  `SPECIALNETS`. Masters carry tier suffixes such as `_upper` and `_bottom`.
- Assign each port a layer and location at IO placement. Keep them thereafter.
  Macro placement may fix additional blocks. PDN must supply both tiers.
  Place all components from global placement onward. Global placement may
  contain overlaps before legalization.
- Use a single flat, mapped, signal-only Verilog module with named cell
  pins. The reader assumes descending, zero-based SRAM buses. The DEF and
  Verilog must describe the same instances and connections. IO through
  legalization must also preserve the input masters and connectivity.

## Try the adapter without an EDA run

Use the one-buffer fixture to exercise the Python interface in a temporary
directory. This example has no native design config, so stop after import.

```bash
demo=$(mktemp -d)
mkdir -p "$demo/results/nangate45_3D/tiny/base"
cp tests/unit/fixtures/stage_exchange/* "$demo/results/nangate45_3D/tiny/base/"
python3 util/stage_exchange.py --repo-root "$demo" run \
  --platform nangate45_3D --design tiny --source base \
  --stage design-opt --bundle "$demo/experiment" --variant trial \
  -- python3 util/example_design_opt.py
ls "$demo/experiment/output"                     # DEF and Verilog
ls "$demo/results/nangate45_3D/tiny/trial"       # DEF, Verilog and original SDC
```

## Run on an existing case

For a separate tool invocation use [stage_exchange.py](../util/stage_exchange.py)
directly. From a completed GCD run, export the source checkpoint to a fresh directory.

```bash
source ./env.sh
work=$(mktemp -d)
bundle="$work/experiment"
python3 util/stage_exchange.py export --platform nangate45_3D --design gcd \
  --source gcd_demo --stage design-opt --bundle "$bundle"
```

Keep `manifest.json` and `input/` unchanged. Give the tool the input files and
matching technology libraries. Put `3_place.def` and `3_place.v` into `output/`.
The first command below stands in for that tool.

```bash
python3 util/example_design_opt.py --input "$bundle/input" --output "$bundle/output"
python3 util/stage_exchange.py validate --bundle "$bundle"
python3 util/stage_exchange.py import --bundle "$bundle" --variant offline_trial \
  --physical --equivalence-script util/yosys_equivalence.py
```

`validate` assembles the full checkpoint in a temporary directory. `import`
repeats the checks on the files it will publish and verifies the source hashes
against the original variant. Choose a new name under `results/`, `logs/`,
`objects/` and `reports/`. Archive the manifest, receipt, tool version,
options, technology inputs and external reports with the experiment.

For a local command with arguments, `run` combines export, execution and
import. Put all flags before `--`. The command runs in the caller's working
directory without a shell. `{input}` and `{output}` expand to absolute
directories. You can also read `TAIWEI_INPUT_DIR`, `TAIWEI_OUTPUT_DIR`,
`TAIWEI_INPUT_STEM` and `TAIWEI_OUTPUT_STEM` from the environment.

If `--repo-root` points to a results snapshot, place the new variant at the
same relative path in a matching checkout before resuming. The OpenROAD
launcher uses its own checkout as the work root.

## Choose validation for your experiment

| Check | Make | Python CLI | What it checks |
| --- | --- | --- | --- |
| Structural | Always | Always | DEF and Verilog agreement, stage-specific changes, fixed components, supply names, SDC and routing presence |
| Physical | Always | `--physical` | OpenROAD reads the DEF with the case libraries and original SDC |
| Logic equivalence | `EQUIVALENCE_SCRIPT=path` | `--equivalence-script path` | A checker you select compares the original and returned netlists |

Repeat the selected checks at import, even after a separate `validate`.
The receipt records each optional check as `passed` or `not_run`.

### Physical checks

OpenROAD checks the design name, clocks, floating inputs and digital drivers.
Supply checks start at PDN and assume one domain per tier (`TOP_VDD`/`TOP_VSS`
and `BOT_VDD`/`BOT_VSS`). Per-tier placement checks start at legalization.
For routed designs it checks route presence and hybrid bond coverage, cut
bounds, width and spacing. Retain [independent routing and DRC evidence](evaluation.md).
These checks cannot certify full connectivity, LVS, thermal limits or bond capacity.

Physical checks require the trusted source variant, including during `validate`.
They use the Makefile and case configuration from the script's checkout.
`--repo-root` selects the parent of the results, logs, objects and reports trees.

### Logic equivalence

Use [the supplied Yosys checker](../util/yosys_equivalence.py) for standard-cell
designs that preserve sequential instance names and masters. It compares
primary outputs and sequential inputs with a combinational SAT miter.
Retiming, remapped state and unmodeled cells need a project-specific checker.
For an explicit Liberty corner set `TAIWEI_LEC_LIBS` to a shell-quoted list of
library paths. Include any external models in the [input snapshot](baselines.md).

A custom checker receives `INPUT_DIR INPUT_STEM OUTPUT_DIR OUTPUT_STEM`.
Compare `$1/$2.v` and `$3/$4.v`, leave both checkpoints unchanged, store
reports elsewhere and exit zero only on success. The output directory is a
temporary copy. The receipt records the checker's path and SHA-256.

## Reproduce the round trip

The [GCD integration test](../test/openroad/check_stage_exchange.py) needs
a previously mapped Nangate45 GCD directory with `gcd_3D.fp.v`,
`partition.txt` and `1_synth.sdc`. It runs a single-threaded backend,
uses each native output as a mock third-party result with the input SDC,
checks the exact three-file import using OpenROAD and Yosys, and starts
the next target in each new variant. It compares the native and DEF-only
routed evaluations in both directions. Keep the scratch directory for logs.

```bash
source ./env.sh
parent=$(mktemp -d)
python3 test/openroad/check_stage_exchange.py results/nangate45_3D/gcd/gcd_demo "$parent/replay"
```

GCD exercises the macro-stage interface on a design without SRAMs. Test a
macro-bearing design separately before drawing conclusions about macro quality.
