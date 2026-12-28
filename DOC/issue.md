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
