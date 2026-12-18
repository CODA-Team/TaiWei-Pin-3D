# Cadence 3D Commercial Flow and Co-Optimization Strategy

Start with the Bash stage list, then follow each Make target to its entry Tcl. Each entry names the checkpoint files, selects options, runs the solver and saves its outputs. PDN, Init, GP and DesignOpt switch tiers inside one process per stage. Macro placement, CTS and the optional post-route ECO passes use separate processes and their own library views. [Makefile](../Makefile) · [Physical stage helpers](../scripts_cadence/physical_stage.tcl)

To try Innovus at just one boundary, start with the [GCD DesignOpt comparison](gcd.md#compare-designopt). It uses a Yosys/OpenROAD front end and requires Innovus only for `cds-design-opt`. The full flow below also needs Genus for synthesis and OpenROAD for partitioning. Check the license and script header notices before running.

## Running and resuming the flow

Inspect both case files with `bash test/common/run_stage.sh <enablement> <variant> cadence <design> cds-show-config`. A fresh launch checks both configurations before cleaning. Set `NUM_CORES` explicitly to override the case. Without a case setting the launcher defaults to 16 threads and standalone Make defaults to 32.

`START_FROM` and `STOP_AFTER` are inclusive. Group names cover both dies. For example, `STOP_AFTER=cds-design-opt` publishes `3_place.{def,v,sdc}` after the bottom pass. Continue the same variant with `START_FROM=cds-cts` or feed that checkpoint to OpenROAD in a fresh variant. The case wrapper accepts `--start-from` and `--stop-after`.

Run `test/commercial/CDS_3D_NEW_FLOW.sh <enablement> <variant> cadence <design>`. A fresh run cleans the selected variant, then runs 2D synthesis, placement and partitioning with `config2d.mk`. Partition also reads the destination library settings from `config.mk` and exports both 3D views. The remaining targets use `config.mk`.

```text
cds-3d-floorplan → cds-3d-io
cds-place-macro-upper → cds-place-macro-bottom
cds-3d-pdn-only
cds-place-init (bottom → upper → bottom)
cds-global-place-rounds (upper → bottom, repeated OUTER_ITERATIONS times)
cds-design-opt (upper → bottom)
cds-cts-owner-tree → cds-cts-receive-opt → cds-cts-finalize → cds-cts-logs
cds-route → cds-restore
```

Selecting `cds-synth` as the start also cleans the variant. A later `START_FROM=<target>` consumes an existing checkpoint in the same run directory. The grouped targets `cds-global-place` and `cds-cts` start at the first pass of each stage. The older name `staged-prects` resumes at the global placement rounds. Use `START_FROM=cds-design-opt` to continue from `3_legalize` produced by either engine.

`SKIP_2D_PART=1` starts from the existing variant's partition at `cds-pre`. `REUSE_2DPART_FROM_VARIANT=<variant>` checks the source, retains unrelated files in the destination and copies the source 2D DEF, netlist, SDC and partition artifacts into the new variant. `CDS_3D_ALLOW_NET_MATRIX.sh` drives comparisons through the same launcher. [Launcher](../test/commercial/CDS_3D_NEW_FLOW.sh) · [Comparison launcher](../test/commercial/CDS_3D_ALLOW_NET_MATRIX.sh)

### Inspect a case before running it

```bash
export NUM_CORES=4
bash test/common/run_stage.sh nangate45_3D gcd_cds cadence gcd cds-show-config
STOP_AFTER=cds-design-opt bash test/commercial/CDS_3D_NEW_FLOW.sh nangate45_3D gcd_cds cadence gcd
bash test/common/open_gui.sh nangate45_3D gcd_cds gcd cds-design-opt --check
START_FROM=cds-cts bash test/commercial/CDS_3D_NEW_FLOW.sh nangate45_3D gcd_cds cadence gcd
```

`cds-show-config` reports values and sources for both `config2d.mk` and
`config.mk`. Set case-specific options in the corresponding design file.
Keep libraries, technology, PDN recipes and cell pairing in the platform.
Check `PROCESS`, `CDS_RC_MODE`, `CDS_PROCESS_NODE` and `CDS_DRC_NODE`
before comparing runs. See the [runtime and DRC policy](RC-evaluation-policy.md#cadence-runtime-and-verification).

## 2D physical synthesis and partition

Use `config2d.mk` through partition. `cds-3d-flow-2dpart` runs all five targets.
`cds-preplace` runs just the middle three. Each target can be restarted separately.

| Target | Input | Published result |
|---|---|---|
| `cds-synth` | RTL and user SDC | `1_synth.v` and `1_synth.sdc` |
| [`cds-floorplan`](../scripts_cadence/innovus_2d_floorplan.tcl) | `1_synth` | `2_1_floorplan.def` |
| [`cds-io`](../scripts_cadence/innovus_2d_io_place.tcl) | `1_synth` and `2_1_floorplan.def` | `2_2_floorplan_io.{def,v}` |
| [`cds-2d-opt`](../scripts_cadence/innovus_2d_opt.tcl) | IO pair and `1_synth.sdc` | `2_3_physical_synth.{def,v}` after `place_opt_design` |
| `cds-tier-partition` | physical synthesis pair and `1_synth.sdc` | [Build ODB](../scripts_openroad/cds_partition_handoff.tcl), run TritonPart and publish `partition.txt` and `<design>_3D.fp.{v,def}` |

For partitioning, OpenROAD reads the connected Innovus DEF directly to preserve aliases on multi-port nets. A legacy DEF without signal nets still uses Verilog plus the floorplan overlay. The partition score follows the configured IO policy. Physical stages and final evaluation use the [shared crossing and HB via definitions](../README.md#reading-cross-tier-metrics).

The integrated preCTS pass can add, remove or resize cells. Partition and 3D mapping must use the **same** post-optimization pair. Neither consumes a new CTS tree. The original constraints are carried forward. `SKIP_CDS_2D_OPT_REPAIR=1` selects `place_design -noPrePlaceOpt`. Make falls back to `SKIP_CDS_PREPLACE_REPAIR`, then `SKIP_2D_OPT_REPAIR`, then `0`. The fallback placement arguments in `CDS_2D_OPT_PLACE_ARGS` inherit `CDS_PREPLACE_ARGS` for older cases.

The 2D pass leaves Genus tie cells intact and defers Innovus `addTieHiLo` to per-die placement. The [shared partition mapper](openroad_3d_cooptimization_strategy.md#tier-partition) moves ties with only remote loads and duplicates ties with loads on both dies. Inspect `Tie move` and `Tie copy` in `2_tritonpart.log`. The `mapping` entry of `partition.result.tcl` records the totals. On a fresh run `STOP_AFTER=cds-pre` aliases `cds-tier-partition`. Explicit `START_FROM=cds-pre` rebuilds views from a saved partition.

`cds-tier-partition` shares the [balance-point queue](openroad_3d_cooptimization_strategy.md#tier-partition) with OpenROAD. By default two OpenROAD processes share 11 points, solving each point once with the same seed. With `NUM_CORES=8`, each process gets four threads. Innovus keeps its normal `NUM_CORES` setting. Set `PAR_BAL_ITERATION`, `PAR_JOBS` and `PAR_SEED` in the case's `config2d.mk` to override the defaults.

## Switching tools

The [two launchers](../test/common/flow_env.sh) share `1_synth.sdc`, `2_3_physical_synth.def`, `2_3_physical_synth.v` and `partition.txt`. The examples use `gcd_cds` from the Cadence run above and `gcd_demo` from the [OpenROAD example](gcd.md). Pass the producing variant to the receiving launcher. Use the same platform, design, mapping and constraints. The OpenROAD launcher cleans its destination on partition reuse. Use a new variant for each comparison.

```bash
REUSE_2DPART_FROM_VARIANT=gcd_cds bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D ord_back openroad gcd
REUSE_2DPART_FROM_VARIANT=gcd_demo bash test/commercial/CDS_3D_NEW_FLOW.sh nangate45_3D cds_back cadence gcd
```

For placement and CTS, [run_hybrid.sh](../test/common/run_hybrid.sh) copies the input DEF, Verilog and SDC to a **fresh** variant and runs exactly the named Make targets. It accepts these inputs.

| First target | Input stem | Required state |
|---|---|---|
| `ord-global-place` or `cds-global-place` | `2_floorplan` | Both tiers, PDN, unplaced instances present |
| `ord-design-opt` or `cds-design-opt` | `3_legalize` | Legalized upper and bottom |
| `ord-cts` or `cds-cts` | `3_place` | PreCTS netlist, legal geometry and current constraints |
| `ord-cts-post` | `4_0_cts` | OpenROAD owner CTS complete |

```bash
# Cadence placement and DesignOpt are complete. Build the clocks in OpenROAD.
bash test/common/run_hybrid.sh nangate45_3D gcd gcd_cds ord_clocks ord-cts ord-cts-post

# OpenROAD has finished ord-legalize. Run Innovus preCTS, then build clocks.
bash test/common/run_hybrid.sh nangate45_3D gcd gcd_demo mix \
  cds-design-opt ord-cts ord-cts-post

# Continue in the resulting variant with the native routing commands.
START_FROM=ord-route-global bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D mix openroad gcd
```

The placement exchange is `3_legalize.{def,v,sdc}` in both directions.

- OpenROAD runs `ord-global-place ord-legalize` together in the hybrid launcher. Its intermediate `3_global_place.odb/.sdc` supports a native restart at `ord-legalize`.
- Innovus runs `cds-global-place`. Its last pass checks both dies and publishes `3_legalize` directly. Continue with `ord-design-opt` or `cds-design-opt`.
- For an old Innovus variant with only `3_global_place`, rerun `cds-global-place-rounds` from `3_place_init`. Do not rename unverified GP files to `3_legalize`.

OpenROAD reads the connected DEF directly with the SDC. A floorplan-only DEF can omit special nets and signal connections. Innovus imports Verilog, SDC and DEF with both ordinary LEF views.

## Floorplan, IO, macro placement and PDN

For identical outlines, use the same mapped netlist, LEF dimensions, utilization, aspect ratio (height/width) and margins (left, bottom, right, top). [Floorplan](../scripts_cadence/innovus_3d_floorplan.tcl) rounds the die to the manufacturing grid. [Row construction](../scripts_cadence/utils.tcl) rounds the lower-left corner up to the active site pitch, then fits complete rows and columns inside the upper-right limit. Each tier starts from the original die. Check the emitted `ROW` coordinates and orientation against the power rails before comparing routing. Different cell areas and macro cuts can alter the usable area.

ASAP7 3D uses the same [RDL technology LEF](../platforms/asap7_3D/lef/asap7_3D.lef) in Innovus and OpenROAD. `HBM_B` runs horizontally and `HBM_T` vertically at 1 µm pitch. The bond via crosses `hb_layer`, a cut layer. After `generateTracks`, the floorplan script rebuilds only `CDS_RDL_LAYERS` using each layer's LEF pitch and offset. Check `TRACKS` in the exported DEF. At 1000 DBU/µm, both RDL layers should start at 16 DBU with a step of 1000 DBU on both axes.

Floorplan uses the larger tier's cell area and target utilization. The partition stage retains its bond budget. Start from a fresh variant when changing the layer stack. Regenerate the mapped views and downstream checkpoints, including saved Innovus databases.

File stems in the checkpoint tables refer to a DEF and Verilog pair under `RESULTS_DIR` unless an extension or an SDC is shown. Before placement, all stages read `1_synth.sdc`. The upper PDN pass carries it forward as `2_floorplan.sdc`.

| Target | Reads | Publishes | Innovus operation |
|---|---|---|---|
| `cds-3d-floorplan` | `${DESIGN}_3D.fp.v` | `2_3_floorplan_3d` | Size the core for the larger tier, create rows on the site grid and generate tracks from the technology LEF. |
| `cds-3d-io` | `2_3_floorplan_3d` | `2_4_floorplan_io` | Plan the port groups, run `editPin` for each side and legalize the pins. |
| `cds-place-macro-upper` | `2_4_floorplan_io` | `2_5_place_macro_upper` | Apply the upper halo and run `place_design -concurrent_macros` and `refine_macro_place`. Fix the macros after placement. |
| `cds-place-macro-bottom` | `2_5_place_macro_upper` | `2_5_place_macro_bottom` | Place and fix bottom macros while retaining the upper locations. Both macro passes snap only movable `placed` seeds to the technology manufacturing grid before DEF export. This does not legalize rows or move fixed macros. |
| `cds-3d-pdn-only` | `2_5_place_macro_bottom` | `2_floorplan.{def,v,sdc}` | Load both tiers once, build bottom then upper, and capture each grid before exporting the stack. |

The default PDN target uses `LEF_FILES` and one Innovus process. The main Tcl hides inactive fixed macros from row cutting and switches inactive master subclasses to COVER. On stacks with different sites, the PDN recipe temporarily uses the current die's row box as the core boundary. This lets the stripes reach the outermost follow pins. It restores the original boundary after the recipe. It fixes the parked macros again before each snapshot because `dumpToGIF` can move unplaced instances. After each image it restores the original classes and verifies the fixed macro locations and orientations. Movable standard cells may remain unplaced for GP. PDN neither inserts tie cells nor restores temporary standard-cell placements. Between tiers it resets stripe and via modes so bottom via preferences cannot change the upper grid. See `2_6_floorplan_pdn.log` for both passes. The GUI opens the final checkpoint with `cds-3d-pdn-only`. Resume at `cds-3d-pdn-only` from `2_5_place_macro_bottom` to rebuild both grids.

[2D IO](../scripts_cadence/innovus_2d_io_place.tcl) and [3D IO](../scripts_cadence/innovus_3d_io_place.tcl) issue `editPin` and `legalizePin` directly. [IO helpers](../scripts_cadence/io_placement_utils.tcl) plan the pin order and coordinates and close the edit batch on failure. The separate 3D-Syn handoff still sources `place_pin.tcl`, which places pins immediately.

`apply_tier_policy` selects the active library, site and net restrictions. [`pc::with_placement_tier`](../scripts_cadence/place_common.tcl) saves the incoming master classes, cell status and locks, then restores them when the pass finishes or fails. Each placement entry calls `rebuild_rows_for_site` and `pmu::reset_tier_halos` explicitly. The latter clears inherited halos and applies the current tier's margins by master. Macro placement retains its additional `-allMacro` command before `place_design -concurrent_macros`. PDN uses the site selected by its stage. Skipping post-route ECO also skips row and halo changes.

Upper macro placement reads the IO DEF and Verilog directly. For an old variant that modified the IO files in place, restart at `cds-3d-io`. Restarting from a later checkpoint preserves its existing buffers. `PIN3D_ALLOW_NET_FLOW` continues to control optimization masks independently.

The first two targets use `LEF_FILES`. Upper macro placement uses `LEF_FILES_BOTTOM_COVER`. Bottom macro placement uses `LEF_FILES_UPPER_COVER`. The separate macro entry scripts keep each tier's command sequence visible. The PDN entry rebuilds each grid using `UPPER_SITE` or `BOTTOM_SITE`, with `PLACE_SITE` as fallback. Platform Tcl controls the PG geometry. [Upper macro entry](../scripts_cadence/innovus_placeMacro_upper.tcl) · [Bottom macro entry](../scripts_cadence/innovus_placeMacro_bottom.tcl) · [PDN entry](../scripts_cadence/innovus_3d_pdn.tcl)

## Placement and DesignOpt

Initial placement, GP and DesignOpt each load the full stack once with ordinary LEFs. They switch inactive masters to COVER in memory. Each pass restores the original master classes, placement states, instance locks and available library cells, then releases only the net locks added for that pass. Images are per pass and cross-tier metrics are per stage. Each stage carries its input SDC forward. The active die selects its rows, library restrictions and tie cells. Inactive COVER standard cells are fixed during each pass. `PIN3D_INACTIVE_TIER_DONT_TOUCH=1` additionally protects their logical instances. Existing net locks are retained. Macros remain fixed. `PIN3D_ALLOW_NET_FLOW=off` makes the effective allow-net class `all`. With the switch enabled, a tier-only mask permits the chosen tier's local nets and mixed nets.

| Target | Active die | Reads | Publishes | Native commands |
|---|---|---|---|---|
| `cds-place-init` | bottom → upper → bottom | `2_floorplan` | `3_place_init` | `place_design`, tie repair, placement check |
| `cds-global-place-rounds` | upper → bottom per round | `3_place_init` | `3_legalize` | `place_opt_design`, tie repair, placement check |
| `cds-design-opt` | upper → bottom | `3_legalize` | `3_place` | `optDesign -preCTS`, tie repair, `refinePlace`, `checkPlace` |

`cds-global-place` groups Init and GP. Each writes one DEF, Verilog and SDC set. `place_design` may change connectivity, so carry the Init netlist forward. Use `STOP_AFTER=cds-place-init` to keep that checkpoint and `START_FROM=cds-global-place-rounds` to rerun GP.

By default GP runs one round. Each `place_opt_design` explicitly requests full GP because Innovus can skip placement on later calls within a session. Explicit `-incremental` and `-incremental_timing` requests take precedence. With `OUTER_ITERATIONS=0`, GP forwards Init's three files unchanged. It can reuse two successful Init checks when the checkpoint hashes, row settings and LEF metadata match the Init manifest. Otherwise it loads the design and checks both dies again. Innovus handles legalization within placement.

DesignOpt runs `optDesign -preCTS` on upper and then bottom. The default command has no `-incr`. Each pass handles optional clock grouping, repairs ties, binds missing supplies and runs `refinePlace` before checking placement. The opposite die stays fixed during that pass. `SKIP_CDS_DESIGN_OPT_REPAIR_DESIGN=1` disables optimization and clock grouping but keeps tie repair and refinement. `SKIP_CDS_DESIGN_OPT_REPAIR=1` also skips those two operations. Supply binding and placement checks still run. For a failed tie connection, see [Innovus tie cell names](issue.md#innovus-tie-cell-names).

The final GP pass on each die and both DesignOpt passes run `checkPlace -noPreplaced` with the other die fixed. If the final GP check fails with repair enabled, that pass tries `refinePlace` once in the same tier view and records the recheck in `*_refined.rpt`. The original report remains available. A remaining violation or unplaced cell blocks publication. Zero-round GP and repair-disabled passes never run this retry. Check the per-pass reports under `REPORTS_DIR`. An interrupted producer leaves a `.incomplete` marker. Rerun that stage to unblock the next consumer. Each placement manifest lists the saved images in pass order under `images` and keeps `png_out` for the last saved image.

[Both engines](../util/tier_options.tcl) resolve `TIER_ALLOW_NET` the same way. In Innovus it applies to Init, GP, DesignOpt, CTS and the optional post-route ECO. The default `active` follows each die. `all` adds no net locks. An explicit `upper-only` or `bottom-only` fixes the chosen class across all passes and warns on the opposite die. `PIN3D_ALLOW_NET_FLOW=off` disables additional net locks throughout.

[Initial placement](../scripts_cadence/innovus_3d_initial_place.tcl) · [Global placement](../scripts_cadence/innovus_3d_global_place.tcl) · [DesignOpt entry](../scripts_cadence/innovus_3d_design_opt.tcl) · [Tier policy](../scripts_cadence/tier_cell_policy.tcl)

After placement, DesignOpt, CTS and post-route optimization, `cds::connect_missing_supplies` fills unconnected VDD/VSS pins on instances whose master ends in `_upper` or `_bottom`. The single-pass router also checks incoming CTS files so older checkpoints can be reused. Existing connections are preserved. Unknown masters are reported without guessing a rail. The two access passes rebind the standard VDD/VSS pins using the same original master suffixes. A logical binding cannot repair a disconnected physical PDN.

## Clock tree, signal routing and reporting

`CTS_LAYER` selects the owner tier. The receiver is the opposite tier. Both passes run an active-tier placement check before export. See `4_cts_upper.rpt` and `4_cts_bottom.rpt`. When a CTS pass fails, `.incomplete` markers prevent a restart from reusing an older downstream result. Rerun the failed pass and every subsequent CTS pass before routing. Make supplies `LEF_FILES_CTS_OWNER`, `LEF_FILES_CTS_RECEIVE` and `LEF_FILES_CTS_FINALIZE` to separate Innovus sessions. The flow records `F2F_CTS_MODE` and `F2F_CTS_HANDOFFS_PER_DOMAIN` as policy metadata. The owner tree and receive optimization do not enforce a physical handoff count per clock domain.

| Target | Reads | Publishes | Native commands |
|---|---|---|---|
| `cds-cts-owner-tree` | `3_place.{def,v,sdc}` | `4_0_cts_owner_tree.{def,v,sdc}` | Build with `create_ccopt_clock_tree_spec` and `ccopt_design`. Run `optDesign -postCTS` on the owner before switching tiers. |
| `cds-cts-receive-opt` | `4_0_cts_owner_tree.{def,v,sdc}` | `4_1_cts_receive_opt.{def,v,sdc}` | Protect the owner tree and run `optDesign -postCTS` on receive. |
| `cds-cts-finalize` | `4_1_cts_receive_opt.{def,v,sdc}` | `4_cts.{def,v,sdc}` | Report clock crossings and publish the routed clock checkpoint. |
| `cds-route` with single-pass routing | `4_cts.{def,v,sdc}` | `5_route.{def,v,sdc}` and `${DESIGN}_postRoute.enc.dat` | Propagate clocks and run one `routeDesign` with `LEF_FILES_ROUTE`. |
| `cds-route` with `CDS_PIN_ACCESS=1` | `4_cts.{def,v,sdc}` and the platform profile | Same route checkpoint, plus the pin and anchor audits | [Route the flipped view, map access vias, route the original view and audit the anchors](cadence_pin_access.md). |
| `cds-restore` | `5_route.{def,v,sdc}` and optional `${DESIGN}_postRoute.enc.dat` | Final summary, evaluation JSON and reports | Prefer `restoreDesign` on the native checkpoint. Import the corresponding text checkpoint when ENC is absent. Run `extract_report -postRoute`. |

`5_route.incomplete` blocks evaluation after a failed route retry. Rerun the failed route before evaluating. For heterogeneous sites the evaluation process temporarily recreates a missing row grid for `timeDesign` without writing to the checkpoint. `cds-final` explicitly imports the text checkpoint and exposes the configured native or SPEF RC evaluation policy.

### Clock tree experiments

The [owner pass](../scripts_cadence/innovus_3d_cts_owner_tree.tcl) runs CCOpt and then `optDesign -postCTS` while the owner rows and libraries are active. The [receive pass](../scripts_cadence/innovus_3d_cts_receive_opt.tcl) switches the LEF views and runs `optDesign -postCTS` on the opposite die. [Finalize](../scripts_cadence/innovus_3d_cts_finalize.tcl) exports the result without further optimization.

Both passes run by default. To measure the owner's contribution, set `SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS=1` in a second variant with identical `3_place` inputs. Compare final setup, hold, DRC and power at the same activity, clock frequency and RC settings. Keep the input-net power policy consistent when comparing clock topologies.

For a flat, shared port clock, a case can set `CDS_CTS_RECEIVE_ROOTS` to a Tcl list of alternating source nets and receive buffer masters. Use the net name, which may differ from the SDC clock name. Start both variants at `3_legalize`. During [DesignOpt](../scripts_cadence/innovus_3d_design_opt.tcl) the [root helper](../scripts_cadence/cts_stage_common.tcl) checks the imported clock, selects the direct sinks on the receive die, and inserts one buffer near their coordinate median before CCOpt locks wires. It verifies the receiver sink set and reports both sink counts. Skipping preCTS optimization also skips insertion.

Use this topology only for direct clock-pin loads on both dies. Gated trees, existing branches and routed inputs require a separate design-specific policy. The branch can reduce vertical clock crossings at the cost of extra clock latency. Check both `4_cts.def` and `5_route.def` for the actual bond vias on the source and `CTS_RECEIVER_NET_*` nets. A single logical branch does not constrain the router to one via.

### Tiered postRoute ECO

Use `make cds-tiered-postroute-eco` from `4_cts` or set `CDS_ROUTE_TARGET=cds-tiered-postroute-eco` in the Bash launcher. `cds-route` remains the default. Layer-Flip runs use `cds-route` to preserve their anchors.

| Restart target | Input | Output | Operation |
|---|---|---|---|
| `cds-route-only` | `4_cts` | `5_0_route` | [Route both dies](../scripts_cadence/innovus_3d_route.tcl) |
| `cds-postroute-receive` | `5_0_route` | `5_1_postroute_receive` | [Receive ECO](../scripts_cadence/innovus_3d_postroute.tcl) with owner COVER |
| `cds-postroute-owner` | `5_1_postroute_receive` | `5_route` | Owner ECO with receiver COVER, then [full-stack ENC export](../scripts_cadence/innovus_3d_postroute_finalize.tcl) |

Each ECO imports DEF, Verilog and SDC in its own LEF view, preserves a compatible row origin, runs `optDesign -postRoute` and checks placement on the active tier. A conflicting site or mixed grid requires row reconstruction. The last step reloads both normal LEFs and saves the ENC consumed by [restore](../scripts_cadence/innovus_3d_restore.tcl). Failed retries leave downstream checkpoints blocked. The standalone owner ENC is diagnostic.

### Innovus snapshots

Run with a working X display. [Snapshot helpers](../scripts_cadence/stage_images.tcl) use Innovus and Tk to write PNG files under `LOG_DIR`. A pass records its image before releasing the active tier. Skips and failed captures leave the manifest image path empty. Set `SKIP_STAGE_IMAGES=1` to disable images and final analysis pictures.

| Stage | View |
|---|---|
| Floorplan, IO and macros | Outline, terminals or active macros |
| PDN | Supply nets after each die, before restoring its view |
| Init, GP and DesignOpt | Each pass, with active cells in cyan for upper and yellow for bottom |
| CTS | Highlight clock nets after owner, receive and export |
| Routing | Routed wires, plus flipped and injected views on Layer-Flip |
| Tiered ECO | Initial route, both active tiers and the final merged layout |
| Restore and final | Merged routing and Innovus analysis pictures |

## Experiment entry points

- [Single case](../test/commercial/CDS_3D_NEW_FLOW.sh) accepts `platform variant cadence design`. The [case runner](../test/common/run_cds_flow.sh) also accepts `--tier-allow-net`.
- [Batch runner](../experiment_scripts/CDS_3D_BATCH.sh) accepts `variant design [design...]`. `PLATFORMS` is a space-separated list. Each platform/design pair starts a separate job. The GCD and JPEG/Swerv launchers retain their original presets.
- [2D comparison](../experiment_scripts/CDS_2D_FLOW.sh) accepts `platform design [variant]`. Run `cds-synth`, `cds-floorplan` and `cds-io` for that variant first. The two 2D passes, clock optimization and post-route ECO use `SKIP_CDS_2D_OPT_REPAIR`, `SKIP_CDS_CTS_OWNER_REPAIR` and `SKIP_CDS_POSTROUTE_REPAIR` respectively. The no-argument preset runs its six cases sequentially. When `clock_opt_design` is available, the standalone 2D flow uses it on the live `place_opt_design` database. A plain placement or an older release uses `ccopt_design`. The 3D CTS process reads a text checkpoint and keeps `ccopt_design`. The [2D power grid](../scripts_cadence/pdn_util.tcl) connects copied rails to the original rail layer and fills missing vias between the mesh layers below and above macros.
- [Hybrid runner](../test/common/run_hybrid.sh) replaces the fixed-host AES experiments. Both of the following examples start from an existing legal placement, fork a new variant and stop at `3_place`.

```bash
bash test/common/run_hybrid.sh nangate45_3D gcd gcd_cds cds_to_ord ord-design-opt
bash test/common/run_hybrid.sh nangate45_3D gcd gcd_demo ord_to_cds cds-design-opt
```

## Case options and repair switches

Set these through the design/platform config or the environment. The `*_ARGS` variables accept Tcl lists and pass additional options to the named native command.

| Option | Command or policy |
|---|---|
| `GENUS_GENERIC_ARGS`, `GENUS_MAP_ARGS`, `GENUS_OPT_ARGS` | Additional Genus synthesis arguments |
| `GENUS_USE_SCAN_SEQS_FOR_NON_DFT` | Empty (default) leaves Genus unchanged. In `config2d.mk`, set `export GENUS_USE_SCAN_SEQS_FOR_NON_DFT ?= 0` to disallow using scan flops as functional logic, or `1` to allow it. Rerun `cds-synth` from RTL in a fresh variant. This does not insert or disable DFT chains; designs with real scan chains still need their chain definitions. |
| `CDS_PREPLACE_FLOORPLAN_ARGS`, `CDS_2D_OPT_ARGS`, `CDS_2D_OPT_PLACE_ARGS` | 2D `floorPlan`, integrated `place_opt_design` and the repair-disabled placement fallback, respectively |
| `CDS_GENERATE_VIAS` | Request explicit `generateVias` during setup. Set to 0 for a stack with fixed-only vias across a boundary |
| `CDS_FLOORPLAN_ARGS` | `floorPlan` for 3D floorplan |
| `CDS_MACRO_PLACE_ARGS` | `place_design -concurrent_macros` on either die |
| `CDS_PDN_BOTTOM_TCL`, `CDS_PDN_UPPER_TCL` | Override the platform PDN Tcl path for a tier |
| `CDS_INITIAL_PLACE_ARGS` | `place_design` in each bootstrap pass |
| `CDS_GLOBAL_PLACE_ARGS` | `place_opt_design` in each normal global round |
| `CDS_GLOBAL_PLACE_NO_REPAIR_ARGS` | `place_design -incremental -noPrePlaceOpt` in repair-disabled global rounds |
| `CDS_DESIGN_OPT_ARGS` | Extra `optDesign` options. The stage runs `-preCTS` and rejects mode overrides. |
| `CDS_PLACE_MODE_ARGS` | Extra `setPlaceMode` options in 3D Init, GP, DesignOpt and CTS. The heterogeneous platform enables checking against fixed wires. |
| `CDS_TIER_FOOTPRINT_FILE` | Platform buffer and inverter classes for libraries that require explicit selection before optimization. An empty value keeps automatic selection. |
| `CDS_CTS_SPEC_ARGS`, `CDS_CTS_ARGS` | `create_ccopt_clock_tree_spec` and `ccopt_design` |
| `CDS_CTS_RECEIVE_ROOTS` | Empty by default. Tcl dictionary of source net and receive buffer pairs, read during `cds-design-opt` |
| `CDS_CTS_OWNER_OPT_ARGS`, `CDS_CTS_RECEIVE_OPT_ARGS` | Extra `optDesign -postCTS` arguments on the corresponding die |
| `CDS_PIN_ACCESS` | `cds-route` defaults to 1 and requires a profile. Set 0 for a single-pass comparison. Staged ECO uses single-pass routing. |
| `CDS_PIN_ACCESS_ITERATIONS` | First-pass detailed routing end iteration. Zero disables timing and SI during harvest only. Defaults to 1 on all platforms using Layer-Flip. |
| `CDS_PIN_ACCESS_PROFILE` | Upper pin layers, cuts and their landing metals. Only the harvest process loads a reversed technology LEF. |
| `CDS_ROUTE_USE_AUTO_VIA` | NanoRoute `-routeUseAutoVia`. Default 1. Nangate45 3D uses 0 for the technology-defined via library. Independent of `CDS_GENERATE_VIAS`. |
| `CDS_ROUTE_ARGS` | `routeDesign` in single-pass routing, route-only or the second Layer-Flip pass |
| `TIMING_DRIVEN_ROUTING` | Defaults to 1. Controls NanoRoute `-routeWithTimingDriven` in 2D and 3D, including staged ECO. Set 0 to disable. SI remains independent. Zero-iteration pin access forces both off during harvest. |
| `DETAILED_ROUTE_END_ITERATION` | NanoRoute detailed-route end iteration, default 20 |
| `CDS_POSTROUTE_OPT_ARGS` | Optional staged `optDesign -postRoute` |

The [heterogeneous platform](../platforms/asap7_nangate45_3D/config.mk) supplies [the buffer and inverter classes](../platforms/asap7_nangate45_3D/util/innovus_buffers.footprint). `CDS_BUF_FOOTPRINT_UPPER` and `CDS_INV_FOOTPRINT_UPPER` select the upper classes. The corresponding `_BOTTOM` values select the lower ones. Innovus ignores manual class selection in automatic mode. `loadFootPrint` switches it to explicit equivalence classes, so keep this file in sync with the timing libraries. The library mask still restricts optimization to active cells.

Each of the following switches uses `1` to skip the named repair and `0` to keep its normal behavior.

| Switch | Effect of `1` |
|---|---|
| `SKIP_CDS_2D_OPT_REPAIR` | Use `place_design -noPrePlaceOpt`. The partition input defers ties to 3D in both modes |
| `SKIP_CDS_INITIAL_PLACE_REPAIR` | Add `-noPrePlaceOpt` to those placement passes and skip tie repair |
| `SKIP_CDS_GLOBAL_PLACE_REPAIR` | Use incremental `place_design -noPrePlaceOpt` and skip tie repair |
| `SKIP_CDS_DESIGN_OPT_REPAIR` | Skip `optDesign`, clock grouping, tie repair and `refinePlace`. Check supplies and placement on each die |
| `SKIP_CDS_DESIGN_OPT_REPAIR_DESIGN` | Skip `optDesign` and optional clock grouping. Tie repair, `refinePlace` and the placement check still run |
| `SKIP_CDS_CTS_OWNER_REPAIR` | Run standalone CTS with `ccopt_design -cts` and skip the owner postCTS pass |
| `SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS` | Default 0. Set 1 to skip only the owner `optDesign -postCTS` after CCOpt. Standalone `-cts` always skips this pass |
| `SKIP_CDS_CTS_RECEIVE_REPAIR` | Default 0. Set 1 to skip the receive-side `optDesign -postCTS` |
| `SKIP_CDS_ROUTE_REPAIR` | Skip the optional Layer-Flip `ecoRoute -fix_drc` pass. Both routing passes and all audits still run |
| `SKIP_CDS_POSTROUTE_REPAIR` | Skip `optDesign` in the optional staged ECO targets |

[Tie insertion](../scripts_cadence/tie_cells.tcl) runs as part of each 3D placement and DesignOpt repair pass. Use `CADENCE_TIE_HILO_MAX_FANOUT` and `CADENCE_TIE_HILO_MAX_DISTANCE` to tune it. Tie repair is scoped to the active die and reconnects the tie cells to its PG nets. `SKIP_STAGE_IMAGES=1` skips stage and final snapshots. `PIN3D_METRIC_REPORT_MODE` defaults to `off`. Choose `summary` for stage cross-tier counts in `LOG_DIR` and `full` for detailed lists and diagnostic netlists. Final evaluation computes the cross-tier counts even when stage reports are off. The GUI launcher reads the stage manifests under `RESULTS_DIR/handoffs`. [Tie-cell helper](../scripts_cadence/place_common.tcl) · [GUI instructions](../test/README.md#inspect-a-checkpoint-in-the-gui)

## Reading the final reports

`cds-final` and `cds-restore` both write `LOG_DIR/innovus_final_summary.txt`. The latest Innovus evaluation replaces that file and leaves `openroad_final_summary.txt` intact.

The final Innovus evaluation runs both checks on the physical process. The existing signal-only count retains its original names. The all-net count includes power and ground. A missing all-net field in an older summary means the check was unavailable.

| Scope | File under `LOG_DIR` | `innovus_final_summary.txt` | `final_metrics.csv` | `innovus_eval.json` |
|---|---|---|---|---|
| Signal | `drc.rpt` | `DRC Violations` | `drc_violations` | `finish__route__drc_errors` |
| All nets | `drc_all.rpt` | `DRC All Nets` | `drc_violations_all_nets` | `finish__route__drc_errors_all_nets` |

Check `Total (info created)` and
`IMPVFC-200 (Special opens)` even if IMPVFC-92 and IMPVFC-94 are zero.
The same values appear in `REPORTS_DIR/innovus_eval.json` as
`finish__route__connectivity_total` and `finish__route__special_net_opens`.
A missing timing value is reported as `N/A`. Check the Layer-Flip
`final_audit.json` separately for all-net DRC and FIXED anchor retention.
