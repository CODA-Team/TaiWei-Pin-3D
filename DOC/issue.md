# Troubleshooting a run

Keep the platform, design, variant, commits and the first failing command together. Start with the [GCD checks](gcd.md#check-the-result) to verify the tool installation. A successful GCD run does not exercise SRAM pin access or macro placement.

## Find the last usable checkpoint

| Symptom | Check | Recovery |
| --- | --- | --- |
| An OpenROAD command such as `apply_tier_policy` is missing | Compare `"$OPENROAD_EXE" -version` and the configured executable with the [research toolchain](../README.md#quick-start). | Source `env.sh` from the flow root and select the matching build. |
| A result exists alongside a `.incomplete` marker | Read the producer's first error and inspect the preceding checkpoint with [open_gui.sh](../test/README.md#inspect-a-checkpoint-in-the-gui) and `--check`. | Rerun the failed producer and all consumers. A prior attempt may have left valid-looking files in the same directory. |
| A single target succeeded but the summary is old | Check the stage log and which variant was updated. | Continue with `START_FROM` at the next stage. A single-target run leaves downstream reports untouched. |
| DRC is zero but timing fails | Read setup and hold counts in `6_finish.rpt` separately from `5_route_drc_count.txt` and electrical checks. | Confirm clocks and [extraction settings](RC-evaluation-policy.md) before changing placement or repair. |
| Two macros overlap in a combined view | Inspect the upper and bottom images separately and check fixed status, rows, halos and blockages on each die. | Overlap across dies can be legal. Investigate same-die overlaps and blockages that survive an inactive-tier switch. |

## F3DGR joint GR exits with empty_route on ASAP7 local nets

[Issue 13](https://github.com/CODA-Team/TaiWei-Pin-3D/issues/13), first reproduced
on 2026-12-30. TaiWei Union `454065c`, F3DGR main-new
`6be9f205`, `asap7_3D/ibex`, variant `homo_joint1`, run `run-mf5htetv`.
The first joint GR in `ord-route` stopped at initial physical layer assignment,
before repair or TritonRoute. Keep this failure as the control.

* Reproduce with the original CTS triple, 16 threads, 1.08 µm joint grid,
  timing3d, sharing and repair enabled. The original log reports 15,281
  attempts, 15,157 materialized nets and 124 missing routes.
* All 124 were bottom-die two-pin cell nets. On `_01949_`, the driver
  `_21434_/Y` selected M1 and `_37291_/A` selected M2 at GCell (15,18).
  M1 on that same cell was a legal candidate for both. The input database
  retains a layer transition but the GR graph maps both ends to node (0,15,18).
  The empty path then triggers the missing-route check.
* Validate a fix with unchanged CTS, legal pin shapes, AP candidates and HBT
  seeds. Keep every logical pin, generate a local guide at the selected cell,
  verify both GR passes and full RC coverage, and check DRT, connectivity,
  physical handoff, ord-final and NDR separately. Do not ignore empty routes.

**Historical two-pin workaround.** The earlier joint adapter in OpenROAD-Research `src/3dgr/src/joint_local_access.hpp`
keeps the selected cell and prefers a shared M1 candidate there when a
two-pin internal net would collapse on projection. It records the choice in
`engine/joint.out.local`. Compare the input IDs in `joint.problem` by parent
name and pins because borrowing can renumber output subnets.

In the independent four-thread `ap_probe4` test both GR inputs and HBT seeds
matched the original byte for byte. Both passes routed 15,157 of 15,157
nonlocal nets, retained 6,132 local nets and supplied RC for 20,901 parents.
All 124 affected nets had their original pins and M1/M2 guides at the selected
cells in the stack input. Repair ran with no inserted buffers or resizes.
This test ends before detailed routing. Track the 16-thread end-to-end
validation separately under `ibex_ap1`.

**Same-cell routing in the joint engine.** The original ASAP7 JPEG and
SweRV runs also reported 1,578 and 1,438 empty routes. Together with Ibex,
61 affected nets have more than two pins. On SweRV `net7937` and
`net13796`, no M1 point is common to all pins in the selected GCell.
Changing the preferred layer cannot cover these cases.

OpenROAD-Research `src/3dgr/src/f3dgr/local_access.hpp` now checks selected
points after pin access selection. A same-die net spanning one GCell and
multiple physical layers has a local access stack and no global search
transaction. Each original pin keeps its layer. The physical steps reach
both the RC tree and the guide writer. Check `[pin3d-local]` and the
per-net segments in `joint.out`. For example, SweRV `net7937` should have
one M1-to-M2 step at (115, 2). Keep the existing nonlocal route, HBT,
connectivity and DRC checks.

Same-layer nets with several common GCells need the selected point too.
The new `joint.out.points` record keeps the guide and the timing model in
the same GCell. On the three initial ASAP7 inputs, choosing the lowest
common coordinate instead would move 103 guides to another GCell.

**Verification.** Two full joint GR passes with repair and metal sharing
covered all RC parents on Ibex, JPEG and SweRV. All 3,140 original failures
had a local M1/M2 step in pass one. After repair, 3,139 stayed local and
JPEG `net322` gained an M2 edge from (27, 44) to (28, 44).
Reduced TritonRoute fixtures retained all placed cells and the power grid,
removed other signals and external ports, and routed the affected nets
with zero DRC. Full-chip ASAP7 DRT remains to be checked for these inputs.

## OpenROAD 2D legalization

On `asap7_nangate45_3D/swerv_wrapper`, the first `detailed_placement` can leave
cells unplaced and report `DPL-0036`. Running `improve_placement` on that state
can then trigger `bad optional access`.

Both 2D drivers keep the first displacement settings. On `DPL-0036`, they restore
the entry coordinates, orientations and placement statuses before retrying once.
`ORD_2D_DPL_RETRY_MAX_DISPLACEMENT` defaults to `300 300` in microns (X and Y).
Set it to an empty value to disable the retry. Check the log for `DPL_2D_RETRY`
and `DPL_2D_RECOVERED`. A failed retry, a failed `check_placement` or any other
placement error stops the stage. The final legalization after mirroring still
must pass before the flow writes the physical synthesis outputs.

## Innovus tie cell names

A SweRV wrapper DesignOpt run on Nangate45 reached the supply reconnection code and reported `IMPDB-1212`. The failing names contained bus indices such as `[1]`. The log showed an extra pair of braces around an instance name. A placement check alone cannot establish that power connections were accepted.

When debugging [tie_cells.tcl](../scripts_cadence/tie_cells.tcl), check the value returned by `dbGet` and the single instance name passed to `globalNetConnect`. A Tcl list containing one name can have a different string representation from the name itself. Verify the actual PG connections on both tiers and the successful publication of `3_place.{def,v,sdc}` before continuing to CTS. Preserve the original `3_legalize` checkpoint for a retry.

## Archived checkpoints

- Older runs could insert split buffers after IO. The current launchers proceed from IO to macro placement. Regenerate 3D IO and downstream files before comparing with an archived run that used the extra step.
- Some archived Innovus macro designs used an experimental LEF with two extra top routing layers. The current heterogeneous stack has 16 routing layers. Rebuild the physical checkpoints with the [current stack](RC-evaluation-policy.md#platform-selection). The ASAP7 bonding RDLs serve a different purpose.
- An archived ASAP7 SweRV run reported 50,466 DRC violations after a legacy owner-tier `optDesign -postRoute`. A tier policy change after `routeDesign` was suspected. The archived result does not isolate the cause. Compare the default `cds-route` with [tiered postRoute ECO](cadence_3d_cooptimization_strategy.md#tiered-postroute-eco) from identical `4_cts` inputs and keep signal and all-net checks separate.

## Archived ariane133 failures

These observations describe older experiments. Check the [current case inventory](../README.md#case-selection-on-union) before trying to reproduce them.

| Platform | Last observation |
| --- | --- |
| `nangate45_3D` | `ord-cts` stopped with Make error 11. The `clk_i_regs` tree had about 19,940 sinks and 3,562 buffers before failure. |
| `asap7_nangate45_3D` | `ord-cts` stopped with Make error 11 after about 19,851 sinks and 5,122 buffers. |
| `asap7_3D` | Pin access during global routing reported `DRT-0073 No access point` on SRAM pins including `rd_out[15]`. Inspect pin geometry, tracks and surrounding obstructions in the relevant tier view. |

The CTS logs establish the point of failure. They do not establish the root cause. Exclude interrupted designs from comparisons of final quality.
