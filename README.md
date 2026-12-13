# Taiwei-3D-Eval

Taiwei-3D-Eval is an end-to-end reproducible physical design (PD) flow for face-to-face 3D ICs,
which leverages Pin3D methodology and mature 2D physical design tools (ORFS and Cadence tools) for high-quality 3D IC implementation.
Our flow allows academic researchers to validate and compare their 3D point tools in a full flow context.

## Quick start

From the repository root, inspect the selected case before starting a full OpenROAD run.

```bash
# Read both configurations without touching results.
NUM_CORES=4 bash test/common/run_stage.sh nangate45_3D baseline openroad gcd ord-show-config

# Run the flow with the installed toolchain.
NUM_CORES=4 bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D baseline openroad gcd
```

Keep case tuning in `designs/<platform>/<case>/config2d.mk` through partitioning and
`config.mk` from `ord-pre` onward. [Configuration and overrides](DOC/openroad_3d_cooptimization_strategy.md#configuration-and-overrides) describes units, precedence and examples.

A fresh run clears the selected variant. To repeat one step or resume a run, see the [experiment examples and stage map](DOC/openroad_3d_cooptimization_strategy.md).

## Inspect an existing stage

Use [one GUI launcher for OpenROAD and Innovus](test/README.md#inspect-a-checkpoint-in-the-gui).
Start with `--check` to see the actual files, then remove it to open the viewer.

```bash
bash test/common/open_gui.sh nangate45_3D swerv_demo_01 swerv_wrapper ord-route-global --check
bash test/common/open_gui.sh nangate45_3D swerv_demo_01 swerv_wrapper cds-design-opt --check
```

## Swerv Wrapper hybrid run

The [hybrid experiment](experiment_scripts/HYBRID_SWERV.sh) runs Cadence physical
synthesis, OpenROAD partitioning and placement, Innovus preCTS optimization, and
OpenROAD CTS through extracted timing. See the [launch instructions](test/README.md#swerv-wrapper-hybrid-flow)
for prerequisites and restart points. The run used Genus and Innovus 25.12
and OpenROAD `2cbb08efe93b11e1e1a878368d4dc42a1c06fbe2`.

## Documentation Map

- [test/README.md](test/README.md)
  Running full cases, rerunning a single stage, evaluating an existing result, and opening GUI handoffs.
- [DOC/openroad_3d_cooptimization_strategy.md](DOC/openroad_3d_cooptimization_strategy.md)
  OpenROAD 3D flow structure, stage contracts, tier policy, DesignOpt buffer trees, and target map.
- [DOC/cadence_3d_cooptimization_strategy.md](DOC/cadence_3d_cooptimization_strategy.md)
  Cadence stages, input and output files, restart points and repair switches.
- [Cadence upper-tier pin access](DOC/cadence_pin_access.md) and [RC evaluation](DOC/RC-evaluation-policy.md)
  Two-pass routing, anchor checks and physical process settings for DRC.
- [DOC/openroad_developer_guide.md](DOC/openroad_developer_guide.md)
  How to integrate a new OpenROAD Research C++ command as a Tcl-wrapped stage and compare it against the baseline flow.
- [DOC/run_experiments_monitoring.md](DOC/run_experiments_monitoring.md)
  `run_experiments.py` monitoring, status files, dispatch logs, and kill/retry workflow.
- [platforms/rc_extract/README.md](platforms/rc_extract/README.md)
  RC rule extraction flow for unified 3D LEF stacks using OpenROAD/OpenRCX plus commercial extraction.
- [DOC/issue.md](DOC/issue.md)
  Known issues, limitations, and current investigation notes.

### Reference tool versions for the paper
- **Open-source PD tools**: [ORFS-Research](https://github.com/ieee-ceda-datc/ORFS-Research) (ORD)
  - **Tested ORFS-Research commit**: `568eb04da9173695d6bfc1b10ba868e0b6b8a9fa`
  - **Bundled OpenROAD commit**: `305d3ba2ddfd00591924cc586ad408179f566afe`
  - Other versions may work but have not been fully validated. If you encounter issues, please open a GitHub issue in this repository.
  - Note: the branch used in the paper differs from the public release; please use the commits above for reproducibility.
- **Commercial PD tools**: Cadence tool suite (CDS)
  - Innovus `v21.39`
  - Genus `v21.39`

### Case selection on `Union`

This branch retains the standard-cell cases `aes`, `gcd`, `ibex`, `jpeg`,
`picorv32`, and `tpu`, plus `swerv_wrapper` as the hard-macro case.
ASAP7 and Nangate45 provide all seven cases; the mixed ASAP7/Nangate45
platform provides `aes`, `gcd`, `ibex`, `jpeg`, and `swerv_wrapper`.
Additional macro cases are available with design inputs and standard OpenROAD launchers.
ASAP7 includes `ariane133`, `blackparrot_2`, `bp_quad`, `leon3_vta_bus`,
`mempool_tile`, `rocket_gemmini`, and `xiangshan_coupledl2`. Nangate45 includes
`bp_quad`, `leon3_vta_bus`, `rocket_gemmini`, and `xiangshan_coupledl2`.

The combined revision has focused flow tests and a real MAGE macro-stage check.
Full RTL-to-final regression of the added cases is in progress. Run the native
OpenROAD flow with `--run-only` when using `run_experiments.py`; the optional
evaluation step uses the existing Cadence evaluation contract.

Set `export PIN3D_MACRO_PLACER = mage` in a design config to use automatic MAGE
generation. Tool installation and runtime settings are described in
[util/mage/README.md](util/mage/README.md).

List the available OpenROAD runs with:

```bash
python3 run_experiments.py --flow ord --list
```

### Environment Setup

- Install **ORFS-Research** first by following the instructions in its repository.
- Update the paths in `env.sh` before running the flow:
  - `WORK_DIR`: Working directory (defaults to the current path)
  - `ORFS_DIR`: Installation directory of **ORFS-Research**
  - `FLOW_HOME`: Root directory of **TaiWei-Pin-3D**
- Make sure to source the environment script in every new shell before launching the flow:

```bash
source env.sh
```

### Example 1: Run the open-source flow for GCD design (3D stack setting: ASAP7 + ASAP7)
```bash
# Run open-source flow for the GCD design (3D stack setting: ASAP7 + ASAP7)
python3 run_experiments.py --flow ord --tech asap7_3D --case gcd
```

### Example 2: Run the commercial flow for GCD design (3D stack setting: ASAP7 + NanGate45)
```bash
# Run commercial flow for the GCD design (3D stack setting: ASAP7 + NanGate45)
python3 run_experiments.py --flow cds --tech asap7_nangate45_3D --case gcd 
```
After running above command (ASASP7-NanGate45-GCD), you can visualize chip layouts using OpenROAD's or Innovus's GUI.

### Example 3: Run the end-to-end flow for the GCD design using the provided bash script (3D stack setting: ASAP7 + NanGate45)
```bash
bash experiment_scripts/gcd.sh
```

<p align="center">
<table align="center" width="90%">
  <tr>
    <td align="center">
      <img src="./README.assets/Bot_PDN.png" width="100%">
      <br>
      <em>(a) Bottom-tier PDN grid</em>
    </td>
    <td align="center">
      <img src="./README.assets/Top_PDN.png" width="100%">
      <br>
      <em>(b) Top-tier PDN grid</em>
    </td>
  </tr>

  <tr>
    <td align="center">
      <img src="./README.assets/BottomCell.png" width="100%">
      <br>
      <em>(c) Bottom-tier standard-cell placement</em>
    </td>
    <td align="center">
      <img src="./README.assets/TopCell.png" width="100%">
      <br>
      <em>(d) Top-tier standard-cell placement</em>
    </td>
  </tr>

  <tr>
    <td align="center">
      <img src="./README.assets/CLK_Net.png" width="100%">
      <br>
      <em>(e) Clock tree synthesis (CTS)</em>
    </td>
    <td align="center">
      <img src="./README.assets/Route.png" width="100%">
      <br>
      <em>(f) Signal net routing</em>
    </td>
  </tr>

  <tr>
    <td align="center">
      <img src="./README.assets/HBT.png" width="100%">
      <br>
      <em>(g) HBTs assigned by the router</em>
    </td>
    <td align="center">
      <img src="./README.assets/Final.png" width="100%">
      <br>
      <em>(h) Final 3D layout</em>
    </td>
  </tr>
</table>


</p>

## How the 3D flow works

The 3D technology stack represents hybrid bonding terminals as special vias. OpenROAD can route across both dies in one database. For local operations, the flow temporarily changes inactive library masters to COVER in memory and restores them before writing the checkpoint. Separate tier libraries preserve the cell geometry and connectivity.

The [OpenROAD guide](DOC/openroad_3d_cooptimization_strategy.md) maps every Make target to its Tcl entry point, inputs, outputs and experiment settings.

## [Enablements](#enablements)
PDK (Process Design Kit) preparation is a foundational component of a robust 3D physical design flow. 
In this repository, we open-source three representative 3D stacking configurations derived from the NanGate45 and ASAP7 platforms in OpenROAD-flow-scripts:
- NanGate45-NanGate45 
- ASAP7-ASAP7
- NanGate45-ASAP7
These configurations cover both **homogeneous** and **heterogeneous** technology stacks and are suitable for benchmarking, algorithm development, and flow validation.


### Example: Build your own 3D PDK 
To illustrate the enablement methodology, we use the **ASAP7–ASAP7** configuration as a representative example. Starting from the standard 2D ASAP7 PDK, we derive a 3D-capable PDK by systematically extending the technology and library views.


- **Face-to-Face (F2F) Stack Modeling**: we model a **face-to-face (F2F)** stack by (i) replicating the original 2D metal stack on each tier, and (ii) introducing a **dedicated cut layer** to represent **hybrid bonding terminals (HBTs)** as vertical vias between tiers. Since the two dies in an F2F configuration are fabricated independently prior to bonding, we implement **symmetric yet electrically isolated power delivery networks (PDNs)** on the top and bottom tiers. This enables independent power supplies and voltage domains, which is essential for modeling heterogeneous 3D integration scenarios.

- **3D Standard-Cell Library Enablement**: we derive **tier-specific standard-cell libraries** from the base 2D library: (i) for each logical cell, we generate two physical LEF masters, where `*_bottom*` is used for the bottom tier and `*_upper*` for the top tier, and (ii) metal layers in each LEF are reassigned to the corresponding tier-local metal stack.

- **Die by Die Optimization**: we provide **COVER LEF** views for both tiers to enable die by die optimization. These views act as physical abstractions that: (i) exclude the inactive tier from overlap, density and congestion calculations, and (ii) preserve cross-tier connectivity and logical correctness.

This enablement strategy allows existing 2D physical design engines to operate on 3D designs with minimal modification, while retaining sufficient fidelity for meaningful tool and algorithm evaluation.


<p align="center">
  <img alt="ASAP7_3D_PDK" width="750" src="./README.assets/ASAP7_3D_PDK.png">
  <br>
  <em>Figure: Metal stack, PDN strategy, and tier abstraction in the 3D ASAP7 PDK.</em>
</p>


## Implementation flows

OpenROAD starts with **2D physical synthesis**. Yosys synthesis, 2D floorplanning, IO placement and placement-based optimization produce the netlist that TritonPart partitions. Mapping the partition to tier-specific masters starts the 3D flow.

Next come **3D floorplan, IO, upper and bottom macro placement, and PDN**. Both launchers feed the IO checkpoint directly to upper macro placement. Innovus goes directly from global placement to DesignOpt. OpenROAD legalizes each die before DesignOpt. CTS builds the owner tree and then optimizes the receive tier. Global and detailed routing use the full stack, followed by extraction and reporting.

<p align="center">
  <img alt="Pin3DFlow" height="600" src="./README.assets/Pin3DFlow.png">
</p>

### Reading cross-tier metrics

Both tools report `Cross-Tier Nets` once per non-supply net with endpoints on both dies, including placed IO. `Same-Tier IO Nets` and unresolved endpoints are separate diagnostics. `HB VIA Count (Phys)` counts routed via instances on the bond cut layer. A single net can have several vias. `mixed_fanout` counts nets with sinks on both tiers.

### Stage-by-stage commands

The table includes default steps, optional experiments and aggregate targets.

| Stage                   | OpenROAD target            | Cadence target             | Notes                                                        |
| :---------------------- | :------------------------- | :------------------------- | :----------------------------------------------------------- |
| **Clean**               | `clean_all`                | `clean_all`                | Remove only the selected experiment variant.                   |
| **2D Bootstrap**        | `ord-3d-flow-2dpart`       | `cds-3d-flow-2dpart`       | OpenROAD runs 2D physical synthesis and partition with `config2d.mk`.       |
| **3D Prep (views)**     | `ord-pre`                  | `cds-pre`                  | Import partition artifacts and build 3D logical views.       |
| **3D Floorplan**        | `ord-3d-floorplan`         | `cds-3d-floorplan`         | Build tier-aware floorplan from the partitioned design.      |
| **3D IO**               | `ord-3d-io`                | `cds-3d-io`                | Tier-aware IO/pin placement.                                 |
| **Macro Place — Upper** | `ord-place-macro-upper`    | `cds-place-macro-upper`    | Place upper-tier macros with inactive-tier abstraction.      |
| **Macro Place — Bottom**| `ord-place-macro-bottom`   | `cds-place-macro-bottom`   | Place bottom-tier macros and merge handoff.                  |
| **3D PDN**              | `ord-3d-pdn-only`          | `cds-3d-pdn-only`          | Both tools build bottom then upper in one database.        |
| **Global Placement** | `ord-global-place` | `cds-global-place` | Cadence runs `cds-place-init` (bottom → upper → bottom) and `cds-global-place-rounds` (upper → bottom per round). Each stage saves one checkpoint. |
| **Legalization** | `ord-legalize` | — | OpenROAD runs `ord-legalize` after GP. Innovus writes `3_legalize.{def,v,sdc}` directly in GP. |
| **Design Optimization** | `ord-design-opt` | `cds-design-opt` | Both engines read `3_legalize` and publish `3_place` after tier-local optimization and checks. |
| **CTS Owner Stage** | `ord-cts` | `cds-cts-owner-tree` | Build the owner clock tree. |
| **CTS Receive Stage** | `ord-cts-post` | `cds-cts-receive-opt` | Receive-side clock optimization. |
| **CTS Publication** | | `cds-cts-finalize` | Publish `4_cts.{def,v,sdc}` for full-stack routing. |
| **Global Route (3D)**   | `ord-route-global`         |                            | Full-stack global routing and tier-local incremental repair. |
| **Detailed Route (3D)** | `ord-route-detail`         |                            | Detailed routing from the global-route database.             |
| **Route (3D)**          | `ord-route`                | `cds-route`                | Cadence selects single-pass or Cell-Flip routing by platform.                  |
| **Final / Reports**     | `ord-final`                | `cds-restore` / `cds-final`              | Final reports, summaries, and restored final database.       |
| **Thermal / Hotspot**   | `ord-hotspot`              |                            | Reuses OpenROAD HotSpot harness.                             |

For the complete [OpenROAD target and file map](DOC/openroad_3d_cooptimization_strategy.md#stage-map), start with `ord-synth` and follow the table through `ord-final`. Each main Tcl declares its stage files. `ord-placement` groups GP, legalization and DesignOpt. `ord-route` groups GRT and DRT. Older per-die commands and `ord-gp2lg` remain for mixed-flow and native 3D-DP experiments.

Run the [Cadence flow](DOC/cadence_3d_cooptimization_strategy.md) from a shell with Genus and Innovus available. A fresh launch cleans the selected variant. `START_FROM` resumes it.

```bash
bash test/common/run_stage.sh asap7_nangate45_3D trial cadence gcd cds-show-config
bash test/commercial/CDS_3D_NEW_FLOW.sh asap7_nangate45_3D trial cadence gcd
START_FROM=cds-route bash test/commercial/CDS_3D_NEW_FLOW.sh asap7_nangate45_3D trial cadence gcd
```

Use the shared launcher to run a single Make target.

```bash
bash test/common/run_stage.sh <enablement> <flow_variant> <use_flow> <design> <make_target>
```

Example:

```bash
bash test/common/run_stage.sh asap7_3D debug_openroad openroad ibex ord-cts
bash test/common/run_stage.sh asap7_nangate45_3D debug_cadence cadence gcd cds-pre
```

Each standard OpenROAD stage with optional repair has an independent
[repair switch](DOC/openroad_3d_cooptimization_strategy.md#stage-repair-switches).
For example, set `SKIP_CTS_POST_REPAIR=1` to legalize the receive tier without
clock-net or timing repair. Leave the switches unset for the design defaults.

### [Outputs](#Outputs)

After runs, you will typically see:

```
results/    # DEF/ODB/LEF/SPEF/GDS, etc.
reports/    # timing/power/HPWL/congestion/clock, etc.
            # images/ contains OpenROAD stage snapshots
logs/       # tool logs and separate OpenROAD and Innovus summaries
objects/    # intermediate DBs and caches
```

Each evaluator writes its own summary under `logs/<platform>/<design>/<variant>/`.
`ord-final` writes `openroad_final_summary.txt`. Both `cds-final` and `cds-restore`
write `innovus_final_summary.txt`, including when evaluating an OpenROAD layout.
The two reports keep their native labels and units. No shared `final_summary.txt`
is updated. The corresponding JSON outputs remain `openroad_eval.json` and
`innovus_eval.json` under the variant's reports directory.

The OpenROAD stage scripts save die-local placement/PDN images immediately
following each pass, plus the GRT congestion and detailed-routing views.
`SKIP_STAGE_IMAGES=1` disables stage and final images. Batch rendering uses
Qt offscreen when `DISPLAY` and `QT_QPA_PLATFORM` are unset; a valid explicit
`DISPLAY` is also supported. Standard QoR reports are written at the end of
each logical phase (including initial placement and iterative GP separately).
Final layout/clock plots remain in the report directory.

## Contacts
We welcome feedback, suggestions and contributions that help improve this repository, including enhanced materials, bug fixes and extensions. Please feel free to reach out via email, GitHub Issues or Pull Requests. Contact information for the maintainers is listed below.
*   **Zhiang Wang** — [zhiangwang@fudan.edu.cn](mailto:zhiangwang@fudan.edu.cn)
*   **Zhiyu Zheng** — [zyzheng24@m.fudan.edu.cn](mailto:zyzheng24@m.fudan.edu.cn)


Before using this repository, please carefully review the header notices in all TCL scripts that invoke commercial EDA tools.
We gratefully acknowledge Cadence and Synopsys for permitting, in an academic research context, the inclusion of limited excerpts of their copyrighted intellectual property for researchers’ use.

If your research, products or publications benefit from this repository, we kindly ask that you cite the relevant papers listed below.


## References
[1] L. Jiang, A. B. Kahng, Z. Wang*, Z. Zheng, "Invited: Toward Sustainable and Transparent Benchmarking for Academic Physical Design Research", Proc. ISPD, 2026.
