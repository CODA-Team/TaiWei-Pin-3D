# OpenROAD 3D flow

Start with the [ordered stage list](../test/openroad/ORD_3D_NEW_FLOW.sh). Each entry is a [Make target](../Makefile) with a main script in [scripts_openroad](../scripts_openroad). Open the main script to see which database is loaded, what runs on each die and which files are written.

For an end-to-end example with screenshots, measured results and a controlled rerun from CTS, see [GCD on Nangate45](gcd.md).

## Run one design

Run from the repository root with the toolchain configured as described in the [README](../README.md). A fresh run clears only the selected variant under `logs`, `objects`, `reports` and `results`. Use a new variant for each experiment you want to keep.

```bash
# Full flow from RTL to final reports
NUM_CORES=4 bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D baseline openroad gcd

# One Make target only. Reuse the floorplan, SDC and physical synthesis seed.
bash test/common/run_stage.sh nangate45_3D baseline openroad gcd ord-global-place

# Resume at legalization, running through Final without cleaning
START_FROM=ord-legalize bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D baseline openroad gcd

# Reuse the partition in a separate experiment, starting at ord-pre
REUSE_2DPART_FROM_VARIANT=baseline PIN3D_GP_TIMING_DRIVEN=0 \
  bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D gp_no_timing openroad gcd
```

Both wrappers use [flow_env.sh](../test/common/flow_env.sh) to select the design config and output directories. The platform, nickname and variant form a common relative path such as `nangate45_3D/gcd/baseline`. Names may contain letters, numbers, underscores, dots, hyphens and plus signs, and must start with a letter, number or underscore.

- `START_FROM` reruns the named stage and everything after it. Use `run_stage.sh` to run a single target. The OpenROAD launcher has no `STOP_AFTER` option. The user supplies its existing inputs. `SKIP_2D_PART=1` resumes at `ord-pre` in the same variant.
- `REUSE_2DPART_FROM_VARIANT` checks the source SDC, optimized DEF/Verilog and partition before clearing the destination. With feedback enabled, the pin assignment is also required. This mode copies only the files needed downstream. To rerun partitioning, use the source variant with its optimized ODB.
- For earlier runs that wrote physical synthesis over `2_2_floorplan_io`, the launcher recognizes the old layout. For direct Make, pass `ORD_PARTITION_INPUT=2_2_floorplan_io` explicitly. In new runs `2_2` is the unoptimized IO checkpoint.
- For direct Make, source `./env.sh`, export `USE_FLOW=openroad DESIGN_DIMENSION=3D` and use the same `WORK_PLATFORM`, `DESIGN_NICKNAME` and `FLOW_VARIANT` in both halves.

```bash
source ./env.sh
export USE_FLOW=openroad DESIGN_DIMENSION=3D WORK_PLATFORM=nangate45_3D
export DESIGN_NICKNAME=gcd FLOW_VARIANT=direct
make DESIGN_CONFIG=designs/nangate45_3D/gcd/config2d.mk ord-3d-flow-2dpart
make DESIGN_CONFIG=designs/nangate45_3D/gcd/config.mk ord-3d-flow
```

## Configuration and overrides

Use the same platform, variant and nickname as the experiment. The wrapper
prints both configurations in separate Make processes. Direct Make inspects
one file. Neither form cleans a variant, creates run directories or starts
Yosys or OpenROAD.

```bash
bash test/common/run_stage.sh nangate45_3D review openroad gcd ord-show-config
make DESIGN_CONFIG=designs/nangate45_3D/gcd/config.mk ord-show-config
make DESIGN_CONFIG=designs/nangate45_3D/gcd/config.mk CORE_UTILIZATION=48 ord-show-config
```

| Where to edit | What belongs there |
| --- | --- |
| `designs/<platform>/<case>/config2d.mk` | RTL, SDC, synthesis and 2D floorplan settings through `ord-tier-partition`. |
| `designs/<platform>/<case>/config.mk` | 3D design inputs, outline, density, halo, legalization budgets and case-specific 3D choices, also read for mapping at partition or restart. |
| `platforms/<technology>/config.mk` | Technology LEF, standard cells, libraries, tracks, RC and platform routing requirements. |
| `platforms/<stack>_3D/partition.mk` | Bond geometry and stack-specific split defaults shared by 2D partitioning and 3D implementation. |
| [Makefile](../Makefile) | Shared defaults, exports and stage commands. |
| Shell or Make command line | One experiment. A full launcher invocation passes exported values to both halves. |

For tunable settings, use `export NAME ?= value`. A Make command-line value
wins over the environment, followed by the case, platform and common defaults.
Design identity and input lists stay explicit. A launcher uses `NUM_CORES=16`
from `env.sh` unless overridden. Direct Make without that environment defaults
to 32. Use a case file to change only one half of a full run.

Direct `ord-*` targets default to OpenROAD. Direct `cds-*` targets default to
Cadence. Select `USE_FLOW` explicitly when combining both in one Make call.
Use `ord-show-config` to check the selected technology, actual HB pitch,
tracks, routing limits and RCX rules before starting a run. The 2D and 3D
processes each load their own technology and cell libraries.

```make
# Example 3D case settings. CORE_UTILIZATION is a percentage.
export CORE_UTILIZATION ?= 45
export GLOBAL_PLACE_ARGS ?= -overflow 0.12
export SKIP_GRT_REPAIR_HOLD ?= 1
```

- `CORE_UTILIZATION=45` means 45%. `CORE_ASPECT_RATIO` is height over width.
  `PLACE_DENSITY` and `PLACE_DENSITY_LB_ADDON` are separate placement controls.
- `RESYNTH_TIMING_RECOVER` defaults to 0. It gates optional timing restructure
  inside [ord-floorplan](../scripts_openroad/floorplan.tcl) in the 2D frontend.
  Its repair switches only gate the surrounding repair calls.
- DPL limits are pairs of distances in microns. The shared fallback is
  `PIN3D_DPL_MAX_DISPLACEMENT`. The tier limits apply to legalization and
  DesignOpt. `PIN3D_CTS_DPL_MAX_DISPLACEMENT` applies to the clock owner.
  `PIN3D_CTS_POST_DPL_MAX_DISPLACEMENT` covers both receive-side passes,
  with `PIN3D_CTS_POST_TIMING_DPL_MAX_DISPLACEMENT` specific to the second.
  GRT uses `PIN3D_POST_DESIGN_DPL_MAX_DISPLACEMENT` and
  `PIN3D_POST_TIMING_DPL_MAX_DISPLACEMENT` after their respective repairs.
- `TIMING_DRIVEN_ROUTING` defaults to 1. OpenROAD uses `-resistance_aware` on
  initial and incremental global routes in 2D and 3D. Set it to 0 in the case
  config or on the Make command line to disable the flag, even when listed in
  `GLOBAL_ROUTE_ARGS`. This switch leaves DRT and timing repair unchanged.
- `GLOBAL_ROUTE_ARGS` replaces the shared GRT arguments. The platform adds its
  grid once, including when a Make command-line override is used. An explicit
  `-gcell_size` takes precedence. A nonempty `DETAILED_ROUTE_ARGS` replaces
  the default DRT options, including `DETAILED_ROUTE_END_ITERATION`.
- List each macro once in `ADDITIONAL_LEFS`. For file-based legacy views,
  Make derives the matching tier's COVER filenames in the same order.
  Override `ADDITIONAL_LEFS_UPPER_COVER` or `ADDITIONAL_LEFS_BOTTOM_COVER`
  for other naming schemes. The standard OpenROAD stages switch views in memory.

The inspection output names the source of each value. A parent skip or
legacy flag is shown when it determines an operation. An unset argument
list leaves the stage to build its options. Check the stage log for the
native command after design-dependent choices.

## Stage map

The first five targets use `config2d.mk`. The remaining targets use `config.mk`. Files are relative to `RESULTS_DIR`. In the table, `.def/.v` denotes two files sharing the same stem. From synthesis through PDN, the original `1_synth.sdc` supplies timing constraints. The 2D floorplan SDC is an inspection copy.

| Make target | Main Tcl | Primary inputs | Published outputs |
|---|---|---|---|
| `ord-synth` | [synth](../scripts_openroad/synth.tcl) (Yosys) | RTL, design SDC, Liberty | `1_synth.v/.sdc` |
| `ord-floorplan` | [floorplan](../scripts_openroad/floorplan.tcl) | `1_synth.v` | `2_1_floorplan.odb/.def/.sdc` |
| `ord-io` | [io_placement_random](../scripts_openroad/io_placement_random.tcl) | `2_1_floorplan.odb` | `2_2_floorplan_io.odb/.def/.v`, optional `io_feedback_assignment.list` |
| `ord-2d-opt` | [technology_dependent_optimization](../scripts_openroad/technology_dependent_optimization.tcl) | `1_synth.v` for baseline, `2_2_floorplan_io.def` for optimization | `2_3_physical_synth.odb/.def/.v` |
| `ord-tier-partition` | [tier_partition](../scripts_openroad/tier_partition.tcl) | `2_3_physical_synth.odb`, `1_synth.sdc` | `partition.txt`, `partition.result.tcl`, `partition.simple_plan.txt`, `partition_sweep/`, `<design>_3D.fp.{v,def}` |
| `ord-pre` (restart only) | [generate_3d_views](../scripts_openroad/generate_3d_views.tcl) | optimized `.v/.def`, `partition.txt`, platform cell map | `<design>_3D.fp.v/.def` |
| `ord-3d-floorplan` | [floorplan_3d](../scripts_openroad/floorplan_3d.tcl) | `<design>_3D.fp.v` | `2_3_floorplan_3d.def/.v/.sdc` |
| `ord-3d-io` | [io_place_3d](../scripts_openroad/io_place_3d.tcl) | `2_3_floorplan_3d.def/.sdc`, `partition.txt`, optional feedback | `2_4_floorplan_io.def/.v/.sdc` |
| `ord-place-macro-upper` | [place_macro_upper](../scripts_openroad/place_macro_upper.tcl) | `2_4_floorplan_io.def/.sdc` | `2_5_place_macro_upper.def/.v/.sdc` |
| `ord-place-macro-bottom` | [place_macro_bottom](../scripts_openroad/place_macro_bottom.tcl) | `2_5_place_macro_upper.def/.sdc` | `2_5_place_macro_bottom.def/.v/.sdc` |
| `ord-3d-pdn-only` | [pdn_3d](../scripts_openroad/pdn_3d.tcl) | `2_5_place_macro_bottom.def/.sdc` | `2_floorplan.def/.v/.sdc` |
| `ord-global-place` | [global_place_3d](../scripts_openroad/global_place_3d.tcl) | `2_floorplan.def/.sdc` and the placed 2D ODB or DEF | `3_global_place.odb/.def/.v/.sdc` |
| `ord-legalize` | [legalize_3d](../scripts_openroad/legalize_3d.tcl) | `3_global_place.odb` or `3_global_place.def`, plus `3_global_place.sdc` | `3_legalize.odb/.def/.v/.sdc` |
| `ord-design-opt` | [design_opt_3d](../scripts_openroad/design_opt_3d.tcl) | `3_legalize.odb` or `3_legalize.def`, plus `3_legalize.sdc` | `3_place.odb/.def/.v/.sdc` |
| `ord-cts` | [cts](../scripts_openroad/cts.tcl) | `3_place.def/.sdc` | `4_0_cts.odb/.def/.v/.sdc` |
| `ord-cts-post` | [cts_post](../scripts_openroad/cts_post.tcl) | `4_0_cts.def/.sdc` | `4_cts.odb/.def/.v/.sdc` |
| `ord-route-global` | [global_route](../scripts_openroad/global_route.tcl) | `4_cts.def/.sdc` | `5_1_grt.odb/.sdc`, `route.guide`, `updated_clks.sdc` |
| `ord-route-detail` | [detail_route](../scripts_openroad/detail_route.tcl) | `5_1_grt.odb/.sdc` | `5_route.odb/.def/.v/.sdc` |
| `ord-final` | [final_report](../scripts_openroad/final_report.tcl) | `5_route.odb` (DEF fallback), `5_route.sdc` | `6_final.odb/.def/.v/.sdc`, `6_final.spef` with RCX |

Use the [external stage interface](stage_exchange.md) to exchange DEF, structural Verilog and SDC from the initialized 3D floorplan through detailed routing. A native global placement also stores ODB for local restarts. Legalization accepts a connected DEF in a fresh variant. The existing OpenROAD/Innovus hybrid launcher groups GP and legalization and uses `3_legalize.{def,v,sdc}` at that boundary. Older pre-PDN restarts fall back to `1_synth.sdc` when a stage SDC is absent.

`ord-preplace` groups 2D floorplan, IO and optimization. `ord-placement` groups GP, legalization and DesignOpt. `ord-route` runs GRT and DRT. These wrappers preserve each step's own log and checkpoint.

## How to change an experiment

Use a Tcl list for each `*_ARGS` variable. For example, `GLOBAL_ROUTE_ARGS='-congestion_iterations 30 -grid_origin {0 0}'` passes two options. [get_env_args and log_cmd](../scripts_openroad/util.tcl) handle list parsing and command logging. Leave an option unset to keep the design or platform default.

### 2D Opt fanout and placement repair

`ord-2d-opt` reads the original SDC for its synthesis baseline. In the separate
optimization process, `MAX_FANOUT_2D` defaults to 32 before timing-driven global
placement. A tighter design limit takes precedence, so a design constrained to
16 keeps 16. The log records both values under `TECH_OPT_MAX_FANOUT`. The flow
leaves the input SDC unchanged. Partition and subsequent stages continue to
read the original constraints.

Global placement handles the first electrical repair. Timing repair and tie
replication run before legalization. After placement improvement and mirroring,
the flow estimates placement parasitics, runs `repair_design`, refreshes the
estimate for the changed netlist and runs `repair_timing`. Final legalization
and `check_placement` precede the last RC estimate, timing report and outputs.

Use `MAX_FANOUT_2D=0` for the SDC limit alone. Set
`SKIP_2D_OPT_REPAIR_POST_DP=1` to omit just the second repair pass. Combining
these two options retains the original repair sequence with guarded legalization.

### Stage repair switches

Use `1` to skip a stage's repairs. To skip one operation, append its suffix to
the stage switch, e.g. `SKIP_CTS_POST_REPAIR_TIMING=1`. A stage skip takes
precedence over every child, including an explicit child `0`. Leave switches
unset to retain design defaults. The main Tcl logs the resolved switches and
the commands it runs. Required legalization, checks, routing and checkpoint
writes still run.

| Target | Stage switch | Operation suffixes | Scope |
| --- | --- | --- | --- |
| `ord-floorplan` | `SKIP_FLOORPLAN_REPAIR` | `_DESIGN`, `_TIMING` | Both sides of the optional timing restructure. |
| `ord-2d-opt` | `SKIP_2D_OPT_REPAIR` | `_DESIGN`, `_TIMING`, `_TIE_FANOUT`, `_POST_DP` | The stage switch also disables the fanout override. `_DESIGN` skips timing-driven GPL and post-DP electrical repair. `_TIMING` skips both timing passes. `_POST_DP` skips only the repairs after mirroring. |
| `ord-design-opt` | `SKIP_DESIGN_OPT_REPAIR` | `_DESIGN`, `_TIMING`, `_TIE_FANOUT` | `_DESIGN` skips buffer removal and electrical repair. `_TIMING` skips setup and power recovery. `PIN3D_LOCAL_TREE_ENABLE` separately controls local trees. |
| `ord-cts` | `SKIP_CTS_OWNER_REPAIR` | `_CLOCK_INVERTERS`, `_CLOCK_NETS`, `_TIMING` | `_CLOCK_NETS` covers both `-repair_clock_nets` in `CTS_ARGS` and optional extra repair after building the tree. |
| `ord-cts-post` | `SKIP_CTS_POST_REPAIR` | `_CLOCK_NETS`, `_TIMING` | Receive-side repairs. The first legalization always runs. The second follows timing repair. |
| `ord-route-global` | `SKIP_GRT_REPAIR` | `_DESIGN`, `_TIMING`, `_SETUP`, `_HOLD` | `_TIMING=1` skips both setup and hold. Each die reroutes once after design repair and once after any enabled timing repair. |
| `ord-route-detail` | `SKIP_DRT_REPAIR` | `_PDN_VIAS`, `_ANTENNAS` | Omit `-repair_pdn_vias layer` from `DETAILED_ROUTE_ARGS` or skip the antenna loop. Native DRT iterations, DRC reporting and final antenna checks still run. |

### Defaults and overrides

The [Nangate45 GCD case](../designs/nangate45_3D/gcd/config.mk) sets `SKIP_GRT_REPAIR ?= 1`. To exercise a particular GRT repair pass on that case, first enable the parent with `SKIP_GRT_REPAIR=0`. Pin access, routing and reporting still run when repair is skipped.

- Set `SKIP_GRT_REPAIR` for new cases and experiments. An explicit legacy
  `SKIP_INCREMENTAL_REPAIR` still overrides a case default. When a caller
  supplies both, `SKIP_GRT_REPAIR` wins. `CTS3D_SKIP_INCREMENTAL_REPAIR`
  only affects `ord-route-3d-cts`. If all children are skipped, there is no
  incremental legalization or rerouting.
- Explicit operation switches take precedence over legacy defaults.
  `OPENROAD_OPT_LG_ENABLE_REPAIR_DESIGN` and `OPENROAD_OPT_LG_ENABLE_TIE_FANOUT`
  are positive enables. `SKIP_CTS_REPAIR_TIMING` and `SKIP_ANTENNA_REPAIR_POST_DRT`
  are skips. `0` allows the operation with its configured arguments and budget.
  The default antenna budget (`MAX_REPAIR_ANTENNAS_ITER_DRT`) is zero.
- CTS preserves `dont_touch` locks across the DEF + SDC handoff and releases
  temporary tier masks before writing either checkpoint. A pre-CTS lock on a
  register can prevent the tree builder from reconnecting its clock pin
  (`ODB-0370`). If the lock is needed only after building the tree, apply
  it in `POST_CTS_TCL`. User hooks control any commands they issue.
- A configured `FASTROUTE_TCL` or `POST_PDN_TCL` must load successfully.
  The stage stops on a missing file or Tcl error to avoid partial settings.

```bash
# Start a fresh experiment, keeping DesignOpt electrical and CTS clock-net repair.
SKIP_DESIGN_OPT_REPAIR_TIE_FANOUT=1 SKIP_CTS_POST_REPAIR_TIMING=1 \
  bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D skip_ties_post_timing openroad gcd

# With existing CTS outputs in this variant, run only GRT setup repair on each die.
SKIP_GRT_REPAIR=0 SKIP_GRT_REPAIR_DESIGN=1 SKIP_GRT_REPAIR_HOLD=1 \
  bash test/common/run_stage.sh nangate45_3D baseline openroad gcd ord-route-global
```

### Global placement

The [main Tcl](../scripts_openroad/global_place_3d.tcl) maps movable cell
centers from the 2D core into the 3D core. It projects cells away from
fixed obstacles and macro halos on their own die. The 3D floorplan
supplies the macros, rows, connectivity and constraints.

- The normal source is `2_3_physical_synth.odb`. A partition import can
  supply the corresponding placed DEF with the LEFs from `config2d.mk`.
  `ORD_PARTITION_INPUT` changes the stem. An incomplete checkpoint, stale
  ODB or missing placed instance stops the run.
- A standalone `2_floorplan` exchange without 2D files or partition, or a
  3D-Syn backend without the usual 2D seed, uses GPL initial placement
  once per tier. This starting point can give different results.
- Each round runs upper then bottom with `-routability_driven` and
  `-skip_initial_place`. `OUTER_ITERATIONS` defaults to 1 and must be
  positive. `PIN3D_GP_TIMING_DRIVEN=1` enables timing weights. Net locks
  and `-keep_resize_below_overflow 0` prevent persistent resizing. The
  previous locks are restored on exit. Set the flag to 0 for a control run.
- `PIN3D_GP_PENALTY=auto` uses the [tier geometry](../scripts_openroad/seed_penalty.tcl).
  Let S be smoothed excess over target density and H raw excess over
  physical capacity, both as fractions of movable demand. The initial
  penalty is `clamp(S * (S + H) / 2, 0.05, 0.50)`. Spare capacity limits
  the growth rate. A numeric override must be finite and at least `8e-5`.
- `GLOBAL_PLACE_ARGS` appends native GPL options. The estimator shares
  `-bin_grid_count` and respects `-max_phi_coef`. Density, padding, timing
  and initialization are stage-owned. Remove obsolete `INITIAL_PLACE_ARGS`
  from local configurations.

Use `ord-show-config` to see the [GP settings](../scripts_openroad/gp_options.tcl)
and their sources before loading a design. To check what actually ran, find
the `global_placement` command under each tier heading in the GP log.
`pin3d_global_placement_pass` builds that command after the row rebuild,
when the active tier's density, penalty and growth cap are known.

`ord-check-placement` validates both option sets without any design files.
`ord-check-global-place` also resolves the seed before invalidating an
existing GP checkpoint. A standalone `ord-design-opt` needs only the
legalized checkpoint.

### Pre-CTS DesignOpt

The [main Tcl](../scripts_openroad/design_opt_3d.tcl) reads `3_legalize`,
optimizes upper then bottom in one database and writes `3_place` for CTS.
Section 5 shows the commands in execution order. The [measurement helpers](../scripts_openroad/prects_utils.tcl)
track overloaded drivers across setup repair. The [tree builder](../scripts_openroad/tier_local_tree.tcl)
handles input ports and internal async branches separately.

The [option resolver](../scripts_openroad/design_opt_options.tcl) runs before
the launcher clears a variant, including partition imports. Direct Make
targets check the options before modifying checkpoints. Use `ord-check-design-opt`
to check repair options, both tree switches and both tiers' displacement
limits, or `ord-show-config` to see the active values and their
sources. Both use the 3D case configuration. Neither needs a loaded design.

| Option | Default | Effect |
| --- | --- | --- |
| `DESIGN_OPT_REMOVE_BUFFERS` | `0` | Keep physical synthesis buffers. Set to `1` to remove eligible buffers before rebuilding local trees. |
| `DESIGN_OPT_CAP_MARGIN` / `DESIGN_OPT_SLEW_MARGIN` | `25` / `25` | Electrical headroom in percent for the normal pass or the final pass with recovery. |
| `DESIGN_OPT_SETUP_MARGIN_PCT` | `4.0` | Setup headroom as a percentage of the shortest positive clock period. |
| `DESIGN_OPT_RECOVER_POWER` | `0` | A positive percentage enables recovery after setup repair. |
| `DESIGN_OPT_INIT_CAP_MARGIN` / `DESIGN_OPT_INIT_SLEW_MARGIN` | `10` / `10` | Initial electrical margins when recovery runs. |
| `DESIGN_OPT_RECOVER_POWER_ITERS` | `2` | Maximum passes per tier. Stop early if no changes are reported. |
| `DESIGN_OPT_POST_SETUP_MARGIN_PCT` | `0.8` | Setup headroom after recovery and the final electrical pass. |

All numbers must be finite. Electrical margins must be at least zero and
below 100. Setup percentages must be nonnegative. Recovery and `TNS_END_PERCENT`
(default 100) accept 0 through 100. The iteration limit must be a positive integer.

For each electrical margin the last matching flag in `REPAIR_DESIGN_ARGS`
wins, including abbreviations such as `-cap` and `-sl`. Next come `CAP_MARGIN`
and `SLEW_MARGIN`, then the pass-specific defaults. The first two sources
apply to both passes. Use the `DESIGN_OPT_*` settings to tune only this stage
since other stages also read the shared RSZ options.

An explicit `SETUP_SLACK_MARGIN`, including zero, overrides both setup
percentages in the design's time unit. With a 2.6 ns clock the default 4%
gives 0.104 ns. With no positive clock period the computed margin is zero.
The stage logs the resolved options and the calculated absolute margins.

Each die gets one electrical pass even when the initial violation count
is zero, since long wires can still need repair. Setup repair runs only
when a timed endpoint misses the target. One additional electrical pass
is allowed if setup creates a new overloaded driver on the active tier,
power recovery changes the design, or the requested margins change.
The stage rechecks setup after a relevant change, then repairs tie fanout,
legalizes and checks the die. The repair switches above remain independent.

```bash
# Inspect both passes without starting OpenROAD.
DESIGN_OPT_RECOVER_POWER=100 DESIGN_OPT_INIT_CAP_MARGIN=8 \
  bash test/common/run_stage.sh nangate45_3D review openroad swerv_wrapper ord-show-config
```

### Alternative targets

- `ord-2d_flow` uses the 2D optimization, CTS, GRT and DRT controls above.
  It has one data timing pass after building the clock tree. Its default
  remains off. Set `SKIP_CTS_POST_REPAIR_TIMING=0` to enable it. The old
  `SKIP_CTS_REPAIR_TIMING` now consistently treats `1` as skip.
- `ord-3dsyn-handoff` uses the floorplan switches when backend optimization
  and timing restructure are enabled. `ord-legalize-upper` and
  `ord-legalize-bottom` use `SKIP_DESIGN_OPT_REPAIR` with `_TIMING` and
  `_TIE_FANOUT` because they run timing repair.
- [Native 3D placement](../scripts_3ddp/README.md) uses `SKIP_3D_DP_REPAIR`
  with `_TIMING` and `_TIE_FANOUT`. [Native 3D CTS](../scripts_3dcts/README.md)
  uses `SKIP_CTS_3D_REPAIR` with `_CLOCK_INVERTERS`, `_CLOCK_NETS`, `_TIMING`
  (Phase 4) and `_HOLD` (independent Phase 6). Changing either clock repair
  invalidates the balanced-tree timing graphs.

### From RTL to a 3D floorplan

1. 2D physical synthesis refines IO, places macros, runs timing- and routability-driven placement, repairs timing and tie fanout, then legalizes. Every retry starts from the same 2D IO DEF. See `2_3_physical_synth/` under the log, report and result directories for each substep.
2. [Tier partition](#tier-partition) runs timing-aware TritonPart and publishes the best two-way assignment. Inspect the plan and the selected candidate before changing the physical outline.
3. In the same OpenROAD process, `ord-tier-partition` loads the destination LEFs and maps the winning assignment. Use `ord-pre` only to rebuild views from a saved 2D DEF, netlist and partition. Regenerate the partition if the instance set changes.
4. `CORE_UTILIZATION` sizes the common 3D outline from the larger tier area. `CORE_ASPECT_RATIO` is height over width. `CORE_MARGIN` accepts one value or `left bottom right top` in microns. IO places bottom then upper using the configured horizontal and vertical layers. See [IO feedback](IO-feedback.md) for the optional experiment.
5. Macro placement has separate upper and bottom targets. `PIN3D_MACRO_PLACER` selects RTLMP or MAGE. A nonempty `RTLMP_ARGS` replaces native options, including halo and utilization. PDN builds bottom and upper grids in one process. `PDN_ARGS` extends generation. Check, report, reset and ripup modes cannot publish a new grid. For single-die debugging, `ord-3d-pdn-only-bottom` writes `2_6_floorplan_pdn_bottom.def/.v` and `ord-3d-pdn-only-upper` reads the DEF plus `1_synth.sdc`.

### Tier partition

Set case-specific values in `config2d.mk`. The production stage reads
`${ORD_PARTITION_INPUT}.odb` and `1_synth.sdc`. Both sweeps include their
endpoints and use `PAR_BAL_ITERATION` points (default 11, minimum 2).

| Production setting | Default | Effect |
| --- | --- | --- |
| `PAR_BAL_ITERATION` | 11 | Total number of balance points, one solve per point |
| `PAR_JOBS` | 2 | Maximum simultaneous OpenROAD processes, including the coordinator |
| `PAR_SEED` | 1 | Same solver seed for every point |
| `NUM_CORES` | Case or launcher default | Total OpenROAD thread budget for partitioning |

Each process loads the 2D database once and takes the next unclaimed point
whenever it finishes a solve. The default queue has **11 solves in total**
shared by two processes. The process count is capped by `PAR_BAL_ITERATION`
and `NUM_CORES`. Each process gets `floor(NUM_CORES / active processes)`
threads and needs its own memory for the database and timing graph.
Use `PAR_JOBS=1` for serial execution. Check `ord-show-config` or
`cds-show-config` for the effective plan.

The coordinator ranks all candidates in sweep order, regardless of finish
order. A failed worker or missing point blocks publication. Only the winner
is mapped. `2_tritonpart.log` lists the candidate scores and worker log
paths. Search those logs for `claimed=` to see who ran each point.
`partition.result.tcl` records `N`, `seed`, `jobs` and `threads_per_job`.
Use separate variants for independent sweeps.

| Mode | Selection | Sweep |
| --- | --- | --- |
| UB | Empty `PAR_SCALE_FACTOR` | Hold the split at 50/50. Vary `-balance_constraint` from `PAR_BAL_LO` to `PAR_BAL_HI` (normally 1 to 6). |
| BB | Two positive area fractions summing to 1 | Hold `PAR_BB_UB` at 1 by default. Add the delta to fraction 0 and subtract it from fraction 1. Defaults for `PAR_BB_DELTA_LO` and `PAR_BB_DELTA_HI` are 0.01 and 0.06. |

For example, the [heterogeneous stack](../platforms/asap7_nangate45_3D/partition.mk)
targets `0.08 0.92`. The candidates range from `0.09 0.91` to `0.14 0.86`.
The area error is measured against the original target. Partition numbers
are provisional until the mapper selects an orientation.

The default Tcl mapper selects the orientation once and reconnects the
mapped pins. It then checks existing tie cells against their signal loads
and output ports. A tie with only remote loads moves to that die and
retains its instance and net names. With loads on both dies, the mapper
creates one extra tie and net on the other die and reconnects only those
loads. The 3D placer chooses physical locations. The IO stage infers
orientation from non-tie instances.

`partition.txt`, cut and area scores describe the raw solver result.
Keep the assignment file for IO port labels, cross-variant reuse and
rebuilding mapped views. The default Tcl path does not call the Python
mapper. The 3D-Syn handoff scripts still import its mapping helpers.
`partition.result.tcl` records `mapping` with `labels_swapped`, `ties_moved`,
`ties_copied` and `pins_reconnected`. Check `2_tritonpart.log` for individual
`Tie move` and `Tie copy` records. Rebuilding with `ord-pre` writes
`2_3d_views.log`. The explicit `PIN3D_VIEW_IMPL=python` comparison baseline
does not perform tie localization.

The HB pitch in microns is `HB_LAYER_WIDTH_UM + HB_LAYER_SPACING_UM`.
The estimate uses the 2D die area and the destination stack's geometry.
It ignores blockages, pin access and routing congestion.

```text
grid        = floor(die_area_um2 / pitch_um²)
max_hb_cuts = floor(grid * HB_VIA_DENSITY)
target      = floor(max_hb_cuts / CUTS_PER_NET)
feasible    = cut <= target + CUT_TOL
```

Density defaults to 0.5, cuts per net to 1 and tolerance to 0. External
platforms without a partition file or explicit geometry fall back to
0.5 µm width and 0.5 µm spacing. Check the effective values in
`partition.simple_plan.txt`. A 2D LEF does not need an HB cut layer.

- `PIN3D_PARTITION_IO_POLICY=legacy` groups ports on `PIN_PARTITION_MODE_B`
  (default 0) for UB, or on the larger realized partition for BB.
  `assigned` uses each port's label. `best_cut` is the selection score.
  `pre_mapping_cross_tier_nets` always uses the port labels and can change
  after tie mapping, optimization or CTS. Physical vias are measured after routing.
- Feasible candidates rank first. BB next minimizes area error. For
  infeasible candidates, the smaller budget excess wins after area error.
  Ties prefer fewer cuts, then smaller UB, then the earlier trial.
  If every candidate exceeds the budget, the stage warns and publishes
  the best attempt with `best_feasible=0` in `partition.result.tcl`.
- `TIER_PARTITION_ARGS` appends native option/value pairs as a Tcl list.
  The stage controls part count, balance, seed, timing awareness and the
  solution path. See `2_tritonpart.log` for coordinator commands and the paths to the
  other workers’ command logs.
- Rerun the partition stage if `partition.incomplete` remains after a failed
  sweep. Mapping, 3D IO and variant reuse reject a stale result in that directory.

The optional [seed experiment](../scripts_openroad/tier_partition_experiment.tcl)
uses the same 2D input and HB budget. It sweeps UB with the solver's native
base balance and counts only cuts between instances. By default it tries
`PAR_SEEDS_PER_POINT=10` consecutive seeds from `PAR_FIXED_SEED=1`.
`PAR_SEED` selects exactly one seed. Set both `PAR_BAL_REF` and
`PAR_BAL_HALFSPAN` to narrow the range. A normal run replaces the partition
in that variant. `PAR_JOBS` and `NUM_CORES` apply to this experiment too.
A worker runs all requested seeds for its claimed point. Only this target
reads `PAR_SEEDS_PER_POINT`.
Use log-only mode to leave all result files untouched.

```bash
# After ord-2d-opt. Run 11 points with two OpenROAD processes and a common seed.
NUM_CORES=8 PAR_BAL_ITERATION=11 PAR_JOBS=2 PAR_SEED=3 \
  bash test/common/run_stage.sh nangate45_3D trial openroad gcd ord-tier-partition

# Run a separate seed experiment without publishing a new partition.
PAR_LOG_ONLY=1 PAR_SEED=4 \
  bash test/common/run_stage.sh nangate45_3D trial openroad gcd ord-test-partition
```

### Placement through routing

- [tier_view.tcl](../scripts_openroad/tier_view.tcl) temporarily changes inactive master types to COVER in memory. The full master types are restored on exit. Row rebuilding uses the active placement site and macro halo. Only temporary halos are removed before publishing. User hard and soft blockages survive.
- Placement blockages have a separate lifetime. On entry the flow sets aside component blockages attached to the opposite tier. On exit it removes temporary macro halos and anonymous placement rectangles created by the pass, then restores incoming component constraints. Global input blockages and system floorplan boundaries stay in force. Routing obstructions use a separate interface.
- For an older DEF with RTLMP `PLACEMENT + SOFT + COMPONENT` entries, restart at macro placement before a mixed-tool run. Innovus preserves the component tag during DEF I/O but cannot use it to isolate placement. When retaining a fixed layout, remove only known RTLMP-generated entries from a copy and restart at PDN. Check both `Placement halo` and `Available Free Area` in GP.
- [Global placement](#global-placement) uses the 2D seed and recomputes density and penalty on the active die.
- `LEGALIZE_ARGS` extends each die's detailed placement. [DesignOpt](#pre-cts-designopt) improves placement and mirrors cells before repair. `DESIGN_OPT_IMPROVE_ARGS`, `DESIGN_OPT_DPL_ARGS` and `REPAIR_DESIGN_ARGS` extend those commands. `PIN3D_DPL_MAX_DISPLACEMENT_UPPER` and `PIN3D_DPL_MAX_DISPLACEMENT_BOTTOM` set per-tier limits.
- With electrical repair and local trees enabled, an overloaded internal net spanning both dies can receive a separate branch for its asynchronous register pins on the active tier. `PIN3D_LOCAL_TREE_MIN_FANOUT` sets the minimum number of eligible loads. The opposite tier rechecks the driver and its loads before finishing a branch.
- DesignOpt builds one local buffer tree per qualifying input net and tier. `PIN3D_LOCAL_TREE_ENABLE=0` disables the pass. Use `PIN3D_PORT_TREE_ENABLE=0` to suppress only port trees. The per-tier input threshold is `PIN3D_PORT_ROOT_MIN_FANOUT` (default 32, falling back to `PIN3D_LOCAL_TREE_MIN_FANOUT`). `PIN3D_LOCAL_TREE_BRANCH_FACTOR` limits each group to 32 loads by default. `PIN3D_LOCAL_TREE_FANOUT_PER_DRIVE` defaults to 24. The builder skips power, ground, nets marked `CLOCK`, SDC clock inputs and nets with `dont_touch`. It counts only editable loads on the active tier toward the threshold. Locked loads stay on their original net. See `reports/.../3_design_opt_<tier>.local_tree.rpt` for the selected cells and fanouts.
- `CTS_LAYER` selects the tree owner. The receive tier repairs the existing tree. Temporary freezes preserve previously fixed cells. Nonempty `CTS_ARGS` replaces native defaults. `CTS_DPL_ARGS` and `CTS_POST_DPL_ARGS` extend the respective placement passes.
- Both tools use [the shared net policy](../util/tier_options.tcl). `TIER_ALLOW_NET=active` follows each die, `all` leaves nets unrestricted and `upper-only` or `bottom-only` pins the class across passes. Geometry-only GP and legalization do not need an optimization mask.
- `PIN3D_ALLOW_NET_FLOW=off` forces the effective net class to `all` during optimization. Inactive-cell protection remains independent of net masking. CTS exempts clock nets from tier masking.
- GRT starts with both tiers visible. Local buffer-tree construction stays in DesignOpt and follows `PIN3D_LOCAL_TREE_ENABLE`. With incremental repair enabled, each die runs electrical repair, legalization and incremental routing, then setup/hold repair and a second legalization and reroute. `GLOBAL_ROUTE_ARGS` applies to every pass except for initial-only guide/report paths. GRT owns the incremental boundaries and restores user locks after them.
- DRT refuses a GRT checkpoint marked `5_1_grt.incomplete`. Retry GRT to clear the marker. `DETAILED_ROUTE_ARGS` replaces the default tuning list. The stage owns the DRC and maze paths. Final uses `RCX_RULES` and additional `RCX_ARGS` when configured.

## Reading results

- `logs/` contains command logs, `io_pin_placement.txt` for both dies, `io_pin_tiers.rpt` and `openroad_final_summary.txt`. When re-extracting metrics from older runs, the reader accepts `final_summary.txt` only if its header identifies OpenROAD. The stage log is published after the command finishes.
- `reports/images/` contains each die's snapshots and the GRT and DRT views. Batch rendering defaults to Qt offscreen without a display. `SKIP_STAGE_IMAGES=1` disables stage and final rendering.
- `reports/` contains phase metrics. GP and DesignOpt each report the completed stack once by default. Set `PIN3D_METRIC_REPORT_MODE=summary` for cross-tier and mixed-fanout diagnostics. In `full` mode the delta report also separates newly crossing clock and data nets. `SKIP_REPORT_METRICS=1` skips standard reports and final evaluation JSON. Final still writes its compact summary.
- `Cross-Tier Nets` counts each non-supply net once when known instance or port endpoints occupy both dies. IO uses the actual pin layers. `Upper_Bottom` and `Upper_Bottom_IO` sum to the total. `Upper_IO` and `Bottom_IO` count resolved same-tier IO only. An unresolved endpoint alone cannot establish a crossing.
- `HB VIA Count (Phys)` counts via instances on `HB_CUT_LAYER` (default `hb_layer`) in regular and special wires. Multiple vias per net are possible. Multiple cut rectangles within one via count once.
- Both evaluation JSONs use `finish__route__hb_via__count__phys` for physical vias. `finish__route__cross_tier_nets__all` and `finish__route__inter_tier_nets` are aliases for the logical count. Historical IO-inclusive totals cannot establish that count on their own. Same-tier IO is metadata.

## Extending the flow

Keep the stage order in the launcher and Make wrappers aligned. Declare stage paths, options, die order and tool calls in the main Tcl. Move reusable calculations to helpers, shared argument handling to `util.tcl` and optional diagnostics to `report_metrics.tcl`. Put process and design choices in the corresponding platform and design configs. Run `python3 -m unittest discover -s tests/unit` and `OPENROAD="$(realpath "$OPENROAD_EXE")" bash test/openroad/tier_route/run.sh` with an absolute OpenROAD path, then compare a fresh variant with an existing baseline.

Mixed and native 3D-DP experiments still use per-die Make targets backed by `legacy_place.tcl` and `legacy_legalize.tcl`. `ord-gp2lg` copies the legacy temporary DEF and Verilog. The default flow uses explicit stage checkpoints throughout.
