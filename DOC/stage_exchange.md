# Running an external 3D stage

[stage_exchange.py](../util/stage_exchange.py) exports one saved checkpoint,
runs or accepts a point tool, and publishes a verified copy under a **new**
variant. It prints the OpenROAD resume command. It never starts the remaining
flow automatically.

## Try the adapter without an EDA run

From the repository root, use a throwaway results tree and the supplied
one-buffer fixture. The [example adapter](../util/example_design_opt.py)
copies the three inputs under their required output names. This exercises
the interface only, with no optimization or QoR claim.

```bash
demo=$(mktemp -d)
mkdir -p "$demo/results/nangate45_3D/tiny/base"
cp tests/unit/fixtures/stage_exchange/* "$demo/results/nangate45_3D/tiny/base/"
python3 util/stage_exchange.py --repo-root "$demo" run \
  --platform nangate45_3D --design tiny --source base \
  --stage design-opt --bundle "$demo/experiment" --variant trial \
  -- python3 util/example_design_opt.py --input '{input}' --output '{output}'
ls "$demo/results/nangate45_3D/tiny/trial"
cat "$demo/experiment/trial.receipt.json"
```

Expect `3_place.def`, `3_place.v` and `3_place.sdc`. The fixture has no
native flow configuration. Reserve the printed resume command for a real case.

## Pick a boundary

Every stem below means exactly three nonempty, regular files with suffixes
`.def`, `.v` and `.sdc`. The source variant must have completed that
checkpoint, including the text views. Older ODB-only checkpoints require a
new text export from the producing stage.

| `--stage` | `input/` stem | `output/` stem | First native stage after import |
| --- | --- | --- | --- |
| `io-place` | `2_3_floorplan_3d` | `2_4_floorplan_io` | `ord-place-macro-upper` |
| `macro-upper` | `2_4_floorplan_io` | `2_5_place_macro_upper` | `ord-place-macro-bottom` |
| `macro-bottom` | `2_5_place_macro_upper` | `2_5_place_macro_bottom` | `ord-3d-pdn-only` |
| `macro-place` | `2_4_floorplan_io` | `2_5_place_macro_bottom` | `ord-3d-pdn-only` |
| `pdn` | `2_5_place_macro_bottom` | `2_floorplan` | `ord-global-place` |
| `global-place` | `2_floorplan` | `3_global_place` | `ord-legalize` |
| `legalize` | `3_global_place` | `3_legalize` | `ord-design-opt` |
| `placement` | `2_floorplan` | `3_legalize` | `ord-design-opt` |
| `design-opt` | `3_legalize` | `3_place` | `ord-cts` |
| `cts-owner` | `3_place` | `4_0_cts` | `ord-cts-post` |
| `cts-post` | `4_0_cts` | `4_cts` | `ord-route-global` |
| `cts` | `3_place` | `4_cts` | `ord-route-global` |
| `route` | `4_cts` | `5_route` | `ord-final` |

The first input is the 3D outline created from the mapped netlist. The native
frontend still uses RTL, partition assignments and mapping files. The external
IO placer selects positions and layers. An experiment that needs to reproduce
a specific partition policy must configure that policy separately.

`macro-place` covers both dies. `placement` covers global placement and legalization. `cts` covers both
clock-tree steps. `route` requires a detailed routed DEF. The internal global
routing checkpoint can contain tool-specific guides, so the public routing
boundary spans both global and detailed routing. Native stages may use private
ODB or ENC state internally. None is copied into the exchange or new variant.

Use TaiWei's mapped formats for both checkpoints.

- DEF must keep the top, rectangular `DIEAREA`, DBU, port names and
  directions, fixed components, and power and ground nets. Preserve the
  `SPECIALNETS` supply routes. Masters have tier suffixes such as `_upper`
  or `_bottom`. IO placement assigns every port a layer and location. Subsequent
  stages preserve them. Macro placers may fix additional blocks. PDN must
  supply both tiers. Starting at global placement, place every output
  component. A global placement may have overlaps before legalization.
- Supply one flat, signal-only structural Verilog module with named cell pins
  and the same mapped instances and connectivity as the DEF. The reader
  assumes descending, zero-based SRAM buses. Map logic to cells first.
  From IO placement through legalization, preserve all masters and
  connectivity across the boundary.
- Copy the input SDC **byte for byte** to keep constraints and Tcl behavior
  fixed for a comparison.

Supply matching LEF, Liberty and technology setup separately. Keep databases,
scratch data, reports and logs outside the two three-file directories.
Symlinks and extra entries there are rejected.

## Run on an existing case

Suppose `results/nangate45_3D/gcd/base/3_legalize.{def,v,sdc}` already
exists. For a tool running elsewhere, export the input first.

```bash
work=$(mktemp -d)
bundle="$work/experiment"
python3 util/stage_exchange.py export --platform nangate45_3D --design gcd \
  --source base --stage design-opt --bundle "$bundle"
```

Keep `manifest.json` and `input/` unchanged. Give the tool a copy of
`input/` and put only `3_place.{def,v,sdc}` into `output/`. For example,
this local call can stand in for the external tool.

```bash
python3 util/example_design_opt.py --input "$bundle/input" --output "$bundle/output"
python3 util/stage_exchange.py validate --bundle "$bundle"
python3 util/stage_exchange.py import --bundle "$bundle" --variant trial --physical
```

`validate` checks the bundle offline. `import` repeats validation on a staged
copy and checks the source hashes against the original results. Use a variant
unused under `results/`, `logs/`, `objects/` and `reports/`. An import
publishes the three checked files together into `results/<platform>/<design>/<variant>/`
and records input and output SHA-256 hashes, checks and the resume target in
`<bundle>/<variant>.receipt.json`. Archive that receipt and `manifest.json`
with your experiment. Preserve the tool version, options, technology inputs
and external reports with the same experiment.

To continue the example, use the emitted command from the matching checkout.
The launcher resolves paths relative to its own repository. If `--repo-root`
points to a results snapshot, first put the new variant at the same relative
path under a checkout with the matching platform and design. Keep `START_FROM`
set so the launcher resumes from the imported checkpoint.

```bash
START_FROM=ord-cts bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D trial openroad gcd
```

For a local executable, the single `run` invocation shown in the demo
performs export, tool execution and import. Put all exchange flags before
`--`. The tool runs in the caller's working directory without a shell.
`{input}` and `{output}` in its arguments expand to absolute directories.
The same paths and stems are available as `TAIWEI_INPUT_DIR`,
`TAIWEI_OUTPUT_DIR`, `TAIWEI_INPUT_STEM` and `TAIWEI_OUTPUT_STEM`.
The CLI captures stdout and stderr in `<bundle>/tool.log`. A failed tool
leaves `run.incomplete` and blocks import even if all files were written.
Retry in a fresh bundle. Use trusted executables and inputs, since executables
inherit the caller's environment and permissions.

## Choose validation for your experiment

- Basic checks run with Python. They compare DEF and Verilog connections,
  check fixed components and supply nets, and require routing on multi-pin
  signal nets for `route`. Route presence alone cannot establish connectivity,
  PDN integrity or DRC. Structural checks alone cannot prove logical equivalence.
- Add `--physical` to `validate`, `import` or `run` to require native
  OpenROAD checks. As OpenROAD executes SDC as Tcl, this requires the
  trusted source variant even during `validate`. These checks use the Makefile
  and design configuration in the checkout containing the script. They assume
  a single supply domain on each tier (`TOP_VDD`/`TOP_VSS` and
  `BOT_VDD`/`BOT_VSS`). The global `--repo-root` option overrides only the
  parent of the results, logs, objects and reports trees.
- To require a logical equivalence checker, add
  `--equivalence-script /absolute/path/to/check`. The executable receives
  `INPUT_DIR INPUT_STEM OUTPUT_DIR OUTPUT_STEM` as four arguments.
  Read `$1/$2.v` and `$3/$4.v` for netlist comparison. Exit zero only
  on success and keep all reports elsewhere. During publication the output
  directory is a temporary copy. A nonzero exit or changes to either checked
  triple fail the operation. The receipt records the script path, SHA-256 and
  success, or `not_run` if omitted.
- Repeat desired flags at import time. A previous standalone validation
  never substitutes for a check on the published copy. For an external
  router, retain independent routed connectivity and DRC evidence. Missing
  router reports cannot establish zero violations.


## Physical and logical checks

`--physical` imports the connected DEF with the selected technology. It checks
the design name, clocks, floating input pins and drivers for ordinary digital
signals. Supply checks start with PDN. Per-tier placement checks start at
legalization. For a routed design OpenROAD checks route presence, hybrid
bond coverage of cross-tier signals, cut bounds, square cut width and
spacing from the technology LEF. This checks the modeled stack. It cannot
certify full routing connectivity, multiple power domains, thermal limits,
process-specific bond capacity or LVS. See [external DRC evaluation](evaluation.md).

For standard-cell designs with retained state elements, use the supplied
[Yosys checker](../util/yosys_equivalence.py) after sourcing the flow environment.

```bash
source ./env.sh
python3 util/stage_exchange.py validate --bundle "$bundle" \
  --physical --equivalence-script util/yosys_equivalence.py
```

The hook reads the design's Liberty files. For a chosen corner, set
`TAIWEI_LEC_LIBS` to a shell-quoted, space-separated list of Liberty paths.
It requires matching sequential instance names and masters, exposes their
pins and proves equality at the primary outputs and sequential inputs using
a combinational SAT miter. Unmodeled cells, retiming and state remapping
require a suitable project-specific checker. A receipt marked `not_run`
provides no equivalence evidence. Keep a hash of any external models in the
[experiment snapshot](baselines.md).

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
