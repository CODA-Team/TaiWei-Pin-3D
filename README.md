# TaiWei-Pin-3D

TaiWei-Pin-3D builds a face-to-face 3D design from RTL using Yosys, OpenROAD and a pair of tier-specific cell libraries. Start with a small design, replace one algorithm, then measure its effect after routing with the same timing constraints and extraction rules.

[First run](#quick-start) · [GCD experiment](DOC/gcd.md) · [OpenROAD stage map](DOC/openroad_3d_cooptimization_strategy.md#stage-map) · [View a checkpoint](test/README.md#inspect-a-checkpoint-in-the-gui) · [Add a stage](DOC/openroad_developer_guide.md)

**For coding agents** · [Run and verify a design](DOC/agent_usage.md) · [Develop and test changes](DOC/agent_development.md)

## Quick start

Use the matching research tools from [TaiWei](https://github.com/CODA-Team/TaiWei). Run the commands below from **TaiWei-Pin-3D** on Linux. The default installation lives under `../ORFS-Research/tools/install`. Export `ORFS_DIR` or the individual executable paths before sourcing [env.sh](env.sh) if the tools are elsewhere.

```bash
source ./env.sh
"$OPENROAD_EXE" -version
"$YOSYS_EXE" -V
export NUM_CORES=4
bash test/common/run_stage.sh nangate45_3D gcd_demo openroad gcd ord-show-config
```

The last command prints both case configurations, their sources and the effective repair switches. It does not start a design run. The Bash launchers source the environment themselves.

**Choose a new variant for each run you want to keep.** Starting the full flow from scratch clears that variant under `results/`, `logs/`, `reports/` and `objects/`. The four launcher arguments are platform, variant, tool and design.

```bash
bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D gcd_demo openroad gcd
run=nangate45_3D/gcd/gcd_demo
cat "logs/$run/openroad_final_summary.txt"
grep -E '^(worst slack|tns max|setup violation count|hold violation count)' "reports/$run/6_finish.rpt"
cat "reports/$run/5_route_drc_count.txt"
```

For automated runs, read the [stage records](DOC/evaluation.md#stage-records): `results/$run/4_cts.manifest.json` describes the CTS checkpoint and `reports/$run/4_cts.metrics.json` records its timing and RC source. Both are enabled by default.

The [GCD walkthrough](DOC/gcd.md) shows how to read the reports, compare routing options from the same clock tree and replace DesignOpt from the same legalized placement.

Both backends default to `TIMING_DRIVEN_ROUTING=1`. OpenROAD uses resistance-aware global routing. Innovus enables timing-driven NanoRoute. Set `TIMING_DRIVEN_ROUTING=0` to compare against the same CTS checkpoint with that option disabled. [GRT repair](DOC/gcd.md#keep-the-clock-tree-fixed) is a separate choice.

<p align="center">
  <a href="DOC/gcd.md#inspect-placement-and-routing"><img src="README.assets/gcd/5_route_routing.webp" alt="Routed GCD design on Nangate45" width="330"></a>
  <br>
  <em>GCD after detailed routing. Open the image to see both placement views and global routing congestion.</em>
</p>

## Test a third-party tool

Replace one stage while keeping the original run intact. This example starts at the GCD legalized placement from [Quick start](#quick-start). The [example tool](util/example_design_opt.py) copies the DEF and netlist unchanged so you can check the interface before trying an optimizer.

```bash
make external-design-opt DESIGN_CONFIG=designs/nangate45_3D/gcd/config.mk \
  SOURCE_VARIANT=gcd_demo FLOW_VARIANT=gcd_trial \
  EXTERNAL_TOOL=./util/example_design_opt.py
```

| Read from `gcd_demo` | Tool writes | TaiWei publishes in `gcd_trial` | Resume at |
| --- | --- | --- | --- |
| `3_legalize.{def,v,sdc}` | `3_place.{def,v}` | `3_place.{def,v,sdc}` | `ord-cts` |

TaiWei keeps the original SDC, checks the files and runs OpenROAD physical checks. Review the result before running the printed CTS command. For a netlist change, see [how to request a logic proof](DOC/stage_exchange.md#logic-equivalence).

[Write an adapter](DOC/stage_exchange.md#write-an-adapter) · [Replace a stage (13 options)](DOC/stage_exchange.md#pick-a-boundary) · [Insert a tool (5 options)](DOC/stage_exchange.md#insert-a-tool-after-a-stage) · [Try it without EDA tools](DOC/stage_exchange.md#try-the-adapter-without-an-eda-run) · [Compare variants](DOC/baselines.md#compare-existing-results)

## How the 3D flow works

The [OpenROAD launcher](test/openroad/ORD_3D_NEW_FLOW.sh) lists the steps in execution order. Follow a target through the [Makefile](Makefile) to its main Tcl to see inputs, options, die order and outputs. The [stage map](DOC/openroad_3d_cooptimization_strategy.md#stage-map) links each target to its script.

| Step | What happens | Checkpoint to inspect |
| --- | --- | --- |
| 2D physical synthesis | Synthesize, floorplan, place IO and optimize a placed design. | `2_3_physical_synth` |
| Partition and mapping | TritonPart scores the candidates. Map the selected cells to tier libraries and move or duplicate ties where needed. | `partition.result.tcl`, `partition.txt`, `<design>_3D.fp.{v,def}` |
| 3D floorplan | Assign IO, place upper and bottom macros separately, then build the two power networks. | `2_floorplan` |
| Placement | Seed from the placed 2D design, run timing- and routability-driven GP, then legalize each die. | `3_global_place`, `3_legalize` |
| DesignOpt | Keep buffers by default, improve placement, build local trees, repair electrical limits, setup and tie fanout, then legalize again. | `3_place` |
| Clock tree | Build the owner tree and optimize the receiving tier. | `4_0_cts`, `4_cts` |
| Routing | Run global routing, optionally repair and legalize by tier, then run detailed routing. | `5_1_grt.odb`, `5_route` |
| Evaluation | Extract parasitics when the platform supplies RCX rules. Check timing, power, connectivity metrics and routing DRC. | `6_final`, `6_finish.rpt`, `openroad_eval.json` |

OpenROAD uses one database for both dies. During tier-local operations, the inactive view can change to COVER in memory. The active die uses its own rows, halos and placement blockages. Two macros may share the same XY footprint on different dies. Check each die separately before interpreting a projected overlap.

### Change one step

Keep tuning in `designs/<platform>/<design>/config2d.mk` through partitioning and `config.mk` for the 3D backend. The mapper also needs the destination platform settings. Put reusable process rules in `platforms/<platform>/`. [Configuration and overrides](DOC/openroad_3d_cooptimization_strategy.md#configuration-and-overrides) explains argument lists, units and precedence.

| Goal | Entry point | What gets rerun |
| --- | --- | --- |
| Inspect files | `test/common/open_gui.sh … --check` | No tools or display required |
| Repeat one target | `test/common/run_stage.sh` | Only that Make target, including any passes it groups |
| Continue from an existing stage | `START_FROM=<target>` on the full launcher | The named stage and the remaining flow |
| Reuse a partition | `REUSE_2DPART_FROM_VARIANT=<source>` on the launcher | Rebuild mapped views, then run the 3D backend |
| Fork a placement or CTS test | [run_hybrid.sh](test/common/run_hybrid.sh) | Copies the required DEF, Verilog and SDC into a new variant and runs exactly the listed targets |

These examples use the GCD results above. Choose the command that matches the task. Rerunning a single upstream stage leaves downstream reports from the previous run until you regenerate them.

```bash
# Resolve the files at the entrance to DesignOpt. Omit --check to open the GUI.
bash test/common/open_gui.sh nangate45_3D gcd_demo gcd ord-design-opt --input --check

# Re-evaluate the current routed database.
bash test/common/run_stage.sh nangate45_3D gcd_demo openroad gcd ord-final

# Use the same partition in another variant and enable incremental GRT repair.
REUSE_2DPART_FROM_VARIANT=gcd_demo SKIP_GRT_REPAIR=0 \
  bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D gcd_repair openroad gcd
```

The [GCD configuration](designs/nangate45_3D/gcd/config.mk) skips incremental repair by default. The partition reuse command rebuilds the whole 3D backend. See [repair controls](DOC/openroad_3d_cooptimization_strategy.md#stage-repair-switches) for stage-specific experiments. A `.incomplete` marker means a checkpoint has not been published successfully. Resolve the failed step before resuming.

### Optional F3DGR routing

TaiWei defaults to `ROUTE_BACKEND=native`. For F3DGR, use `Union` in TaiWei-Pin-3D
and `pesudo-3d` in OpenROAD-Research.
[Build OpenROAD with CMake and Python support](scripts_3droute/f3dgr_engine/README.md#build-on-linux)
in `ORFS-Research/tools/OpenROAD`. Joint GR, TritonRoute and the
OpenDB adapter use the same installed `openroad` in separate processes.
Select F3DGR with one setting. Use a fresh variant for each full run.

```bash
ROUTE_BACKEND=f3dgr \
  bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D gcd_joint openroad gcd
```

This selects two full joint GR passes with metal sharing and repair between
passes. Homogeneous platforms run TritonRoute once on the stack.
For `asap7_nangate45_3D`, the same command with the mixed platform name
routes each die separately and reassembles the original nets and HBTs.
GCD's native repair skip does not apply. Its DRT
iteration limit still defaults to 5. Add `DETAILED_ROUTE_END_ITERATION=20`
to raise it. For fixed-site GR with split DRT, add `F3DGR_MODE=fixed`.

To use an existing `4_cts` checkpoint instead, set `DESIGN_CONFIG` and
`FLOW_VARIANT` for that variant and run `make ord-route && make ord-final`
with the same settings. The [routing guide](scripts_3droute/f3dgr_engine/README.md#run-from-cts)
describes the inputs and checks.

1. The first joint solve supplies full-stack RC estimates. Repair can edit
   cross-die nets while respecting input locks and TaiWei's tier masks.
2. On the upper die and then the bottom die, OpenROAD updates RC after
   each enabled design, setup and hold repair. Changed nets receive placement
   estimates. Unchanged nets retain their previous RC. With all phases enabled
   there are six RC updates and no intervening GR.
3. The second full GR rebuilds the routes, HBT plan and guides. Joint GR
   allows metal sharing by default. A same-die net may borrow a segment on
   the other die through two extra HBTs.
4. TritonRoute fixes the final HBTs and confines each subnet to its die.
   It can move ordinary access vias. The flow restores and checks the parent
   nets before publishing `5_route`.

[Incremental routing](scripts_3droute/f3dgr_engine/README.md#incremental-joint-routing)
is an explicit experiment with `F3DGR_INCREMENTAL=1`. The optional
[DRC window check](scripts_3droute/f3dgr_engine/README.md#independent-merged-drc-check)
is also off by default. Enable it explicitly with `PIN3D_DRC_TILES=1`.

### Direct mixed interface and experimental directional spacing

The mixed profile uses fixed M10 and M6_m ports for each HBT in split DRT.
Regenerate the floorplan and CTS for the 2.0 µm M10 X tracks. The stock
M9 Y pitch remains 1.6 µm. The bottom and top DRT grids default to 2.85
and 1.08 µm, respectively. Both joint solves
can route on M9 and M10. TritonRoute selects the ordinary vias. The assembly
step restores only the HBT at the selected coordinate. The mixed platform
uses a 1.0 µm minimum HBT cut pitch on both axes. Vertical M10 tracks and
every sixteenth horizontal M6_m track give a 2.0 × 1.024 µm candidate grid.
M10 pads require at least 1.6 µm between centers in a column, so adjacent
candidate rows in one column cannot both be used. The partition estimate
uses nominal cut pitch and does not account for these exclusions.
The planner leaves M9 track selection and via9 placement to TritonRoute.
See the [split DRT settings](scripts_3droute/f3dgr_engine/README.md#split-drt).

Use a fresh CTS variant for the [directional experiment](scripts_3droute/direct_hbt.py).
The following command runs through both joint solves, repair and per-die input
generation. Omit the last flag for detailed routing and final evaluation.

```bash
bash scripts_3droute/direct_route.sh gcd /absolute/path/to/original-cts direct_xy --guides-only
```

The derived LEF uses the historical 32 nm cuts and a 1.6 um horizontal minimum. Its
LEF58 table permits 1.0 um for exactly aligned vertical pairs. Actual
M6_m tracks give a 1.024 um row step. The fixed 800 nm M10 pads still need
800 nm clearance. Before each solve a conservative static mask excludes
neighboring rows in a column and keeps the original obstacle exclusions.
This yields a minimum of two row steps per column on this grid. Check
`export_summary.json` for the pitch and mask count. The direction and
landing guards apply to mandatory and borrowed HBTs. This is an experimental
technology assumption, and its reports must be kept separate from the control.

### Experimental two-RDL view (heterogeneous only)

The joint stack flow works with the original Nangate45 and ASAP7 technology
views. Neither homogeneous platform needs the following experiment. To test
separate HBT landing metals in an existing heterogeneous design, use the same
OpenROAD installation as above and a fresh output variant. Keep the source CTS read-only.

```bash
bash scripts_3droute/rdl_route.sh gcd /absolute/path/to/cts gcd_rdl
RDL_ALIGN_M9=1 bash scripts_3droute/rdl_route.sh gcd /absolute/path/to/cts gcd_rdl_m9
RDL_ALIGN_M9=1 RDL_TOP_PITCH_NM=1000 RDL_BOTTOM_PITCH_NM=1600 \
  bash scripts_3droute/rdl_route.sh gcd /absolute/path/to/cts gcd_rdl_asym
```

The [view generator](scripts_3droute/rdl.py) copies the two bonding metals from
ASAP7, adds a local contact to each die and preserves the heterogeneous HBT
cut rule. It inserts just the extra track grids and matching clock rule entries
into the copied DEF. Only zero-origin rectangular 1000 DBU/um designs with
the standard CTS NDR or no NDR are supported. The routing grid is 1.89 um.
Both RDL pitches default to 800 nm. The top vertical tracks provide candidate
X coordinates and the bottom horizontal tracks provide candidate Y coordinates.
The HBT cut rule requires 1000 nm between aligned centers. The M10 access
pad imposes a separate 1600 nm spacing between candidate centers in the
RDL generator. Track pitches leave the 32 nm wire widths unchanged.
The optional M9 alignment intersects candidate rows with physical M9 tracks
and can leave too few rows for some pitches. It never fixes signal vias.
The [experimental extraction tables](scripts_3droute/rdl_rcx.py) use proxy
environments. Validate the uncalibrated RC data and routing convergence before
drawing timing conclusions. The launcher leaves both original platforms intact.

## Enablements

| Platform | Upper die | Bottom die | Routing layers in the shared LEF |
| --- | --- | --- | ---: |
| [nangate45_3D](platforms/nangate45_3D/config.mk) | Nangate45 | Nangate45 | 19 |
| [asap7_3D](platforms/asap7_3D/config.mk) | ASAP7 | ASAP7 | 15 |
| [asap7_nangate45_3D](platforms/asap7_nangate45_3D/config.mk) | ASAP7 | Nangate45 | 16 |

### Adapting a stack

Start with the Nangate45 files used by GCD. Keep technology settings in `platforms/` and design choices in `designs/`.

1. Define both routing stacks and their bond interface in the [technology LEF](platforms/nangate45_3D/lef/nangate45_3D.lef). Match the [track definitions](platforms/nangate45_3D/make_tracks.tcl) and [routing limits](platforms/nangate45_3D/fastroute.tcl) to the layer names and pitches.
2. Bind the cell LEFs, Liberty files, placement sites and supply nets in the [platform configuration](platforms/nangate45_3D/config.mk). Check that each mapped master has the right pins and orientation on its own die. OpenROAD can change the inactive view in memory.
3. Check the [partition parameters](platforms/nangate45_3D/partition.mk), both PDN grids and the [RC models](DOC/RC-evaluation-policy.md). Regenerate databases after changing the stack. Verify GCD first, then test macro placement and pin access with a larger design.

<details>
<summary>Stack construction and example layouts</summary>

<img src="README.assets/ASAP7_3D_PDK.png" alt="Illustration of the ASAP7 metal stack and tier views" width="750">

These images illustrate the layout concepts. The platform configuration and stage map above define the current layers and file names.

<table align="center" width="90%">
  <tr>
    <td align="center">
      <img src="./README.assets/Bot_PDN.png" alt="Bottom PDN" width="100%">
      <br>
      <em>(a) Bottom-tier PDN grid</em>
    </td>
    <td align="center">
      <img src="./README.assets/Top_PDN.png" alt="Upper PDN" width="100%">
      <br>
      <em>(b) Top-tier PDN grid</em>
    </td>
  </tr>

  <tr>
    <td align="center">
      <img src="./README.assets/BottomCell.png" alt="Bottom placement" width="100%">
      <br>
      <em>(c) Bottom-tier standard-cell placement</em>
    </td>
    <td align="center">
      <img src="./README.assets/TopCell.png" alt="Upper placement" width="100%">
      <br>
      <em>(d) Top-tier standard-cell placement</em>
    </td>
  </tr>

  <tr>
    <td align="center">
      <img src="./README.assets/CLK_Net.png" alt="Clock tree" width="100%">
      <br>
      <em>(e) Clock tree synthesis (CTS)</em>
    </td>
    <td align="center">
      <img src="./README.assets/Route.png" alt="Routing" width="100%">
      <br>
      <em>(f) Signal net routing</em>
    </td>
  </tr>

  <tr>
    <td align="center">
      <img src="./README.assets/HBT.png" alt="Bond interface" width="100%">
      <br>
      <em>(g) HBTs assigned by the router</em>
    </td>
    <td align="center">
      <img src="./README.assets/Final.png" alt="Final layout" width="100%">
      <br>
      <em>(h) Final 3D layout</em>
    </td>
  </tr>
</table>

</details>

### Case selection on Union

`gcd`, `aes`, `ibex`, `jpeg` and `swerv_wrapper` have configurations on all three stacks. Both homogeneous stacks also provide `picorv32`, `tpu`, `bp_quad`, `leon3_vta_bus`, `rocket_gemmini` and `xiangshan_coupledl2`. ASAP7 also includes `ariane133`, `blackparrot_2` and `mempool_tile`. A case directory indicates available inputs. Check [known issues](DOC/issue.md) and the actual launcher inventory before starting a batch. [MAGE](util/mage/README.md) is optional.

```bash
python3 run_experiments.py --flow ord --tech nangate45_3D --case gcd --run-only --list
python3 run_experiments.py --flow ord --tech nangate45_3D --case gcd --jobs 1 --run-only
```

`--run-only` keeps the native OpenROAD final report. Omitting it adds a separate Innovus evaluation through `eval.sh`. The batch wrappers use their own default variant names. See [job monitoring](DOC/run_experiments_monitoring.md).

## Outputs

Set `run=nangate45_3D/gcd/gcd_demo`, replacing the platform, design and variant for other runs. The OpenROAD defaults produce the following files.

| Question | Files |
| --- | --- |
| What ran? | `logs/$run/` contains command logs, partition worker logs and `openroad_final_summary.txt`. |
| Can I resume? | `results/$run/` holds the stage databases, DEF, netlists and SDC. `objects/$run/` contains tool work files. |
| Did timing close? | `reports/$run/6_finish.rpt` contains setup and hold checks. Consult `logs/$run/openrcx_config.txt` and `results/$run/6_final.spef` to verify extraction. |
| Are there routing or electrical violations? | `reports/$run/5_route_drc_count.txt` records routing DRC. The final report separately lists max slew, capacitance and fanout violations. |
| Can I inspect the layout? | `reports/$run/images/` holds stage snapshots. Use [the GUI](test/README.md#inspect-a-checkpoint-in-the-gui) for a saved checkpoint. `SKIP_STAGE_IMAGES=1` disables automatic images. |
| Can I compare runs? | `reports/$run/openroad_eval.json` contains native metrics. See the [published case results](DOC/baselines.md#published-runs-for-2026-12-17). Check the clock, units, RC deck, activity assumptions and run provenance first. |

### Reading cross-tier metrics

A partition cut is a score on the 2D input graph. After physical implementation, `Cross-Tier Nets` counts each non-supply net with known endpoints on both dies once. The die of a placed IO comes from its pin layer. `Same-Tier IO Nets` is separate. `HB VIA Count (Phys)` counts physical via instances on the bond cut layer. One net can use several vias. See the [worked example](DOC/gcd.md#three-different-counts).

## Optional tool paths

[Cadence and hybrid experiments](DOC/cadence_3d_cooptimization_strategy.md) require the appropriate licensed tools. The two engines can exchange placement, optimization and clock checkpoints. Keep routing native to the chosen backend. OpenROAD has separate GRT and DRT stages. Innovus uses `cds-route` with [platform-specific upper-tier access](DOC/cadence_pin_access.md), or a separate tiered postRoute ECO experiment. `cds-restore` evaluates the routed design. `cds-final` can evaluate a text handoff. Both write `innovus_final_summary.txt` and `innovus_eval.json` separately from the OpenROAD files.

## Documentation map

- [Commands, GUI, batch and CI](test/README.md) · [OpenROAD options and stages](DOC/openroad_3d_cooptimization_strategy.md) · [IO feedback](DOC/IO-feedback.md)
- [Developer guide](DOC/openroad_developer_guide.md) · [3D-Syn](scripts_3dsyn/README.md) · [Native detailed placement](scripts_3ddp/README.md) · [Native CTS](scripts_3dcts/README.md)
- [RC evaluation policy](DOC/RC-evaluation-policy.md) · [RC calibration](platforms/rc_extract/README.md) · [Troubleshooting](DOC/issue.md)

### Reference tool versions for the paper

For comparisons with the published setup, keep the paper-era tool versions separate from the Union example. The public reference used ORFS-Research `568eb04da9173695d6bfc1b10ba868e0b6b8a9fa`, OpenROAD `305d3ba2ddfd00591924cc586ad408179f566afe` and Cadence Innovus and Genus v21.39. The paper branch differs from the public release. The [GCD run record](DOC/gcd.md) lists the versions used for that example.

## Contacts
We welcome feedback, suggestions and contributions that help improve this repository, including enhanced materials, bug fixes and extensions. Please feel free to reach out via email, GitHub Issues or Pull Requests. Contact information for the maintainers is listed below.
*   **Zhiang Wang** — [zhiangwang@fudan.edu.cn](mailto:zhiangwang@fudan.edu.cn)
*   **Zhiyu Zheng** — [zyzheng24@m.fudan.edu.cn](mailto:zyzheng24@m.fudan.edu.cn)


Before using this repository, please carefully review the header notices in all Tcl scripts that invoke commercial EDA tools.
We gratefully acknowledge Cadence and Synopsys for permitting, in an academic research context, the inclusion of limited excerpts of their copyrighted intellectual property for researchers’ use.

If your research, products or publications benefit from this repository, we kindly ask that you cite the relevant papers listed below.


## References
[1] L. Jiang, A. B. Kahng, Z. Wang*, Z. Zheng, "Invited: Toward Sustainable and Transparent Benchmarking for Academic Physical Design Research", Proc. ISPD, 2026.
