# Placement-informed IO feedback (experimental)

Set `PIN3D_IO_FEEDBACK=1` consistently for both the 2D `ord-io` /
`ord-tier-partition` stages and the later 3D flow. The default is disabled.

The enabled 2D flow runs the existing initial IO assignment and coarse global
placement, then repeats IO assignment using actual placed instance locations,
runs one incremental global placement, and updates placement parasitics. It
writes `RESULTS_DIR/io_feedback_assignment.list`, containing each signal port's
boundary side and normalized coordinate along that side. The partition entrypoint rebuilds placement parasitics in its own OpenROAD
process; `PIN3D_PARTITION_ESTIMATE_RC=1` provides the same estimation for a
control with feedback disabled. The launcher uses the same experiment directory for 2D and 3D.
A reused variant must include the feedback file when this option is enabled.

The enabled 3D IO stage requires that handoff and the matching partition file.
It retains the boundary side and along-edge order, scales coordinates to the
new die dimensions, and maps each port to its partition-assigned tier's metal
layers. Slots use two routing pitches and a two-pitch corner margin. A
monotone, deterministic slot assignment resolves collisions introduced by die
shrinking, followed by `place_pin -force_to_die_boundary` track snapping.
Missing/duplicate ports, malformed records, insufficient edge capacity, or
post-snap spacing violations fail instead of falling back to the old placer.
`io_feedback_mapping.rpt` records intended and actual positions;
`io_pin_tiers.rpt` checks the assigned layers against the partition.

This first experiment uses geometry and connectivity, without a new slack or
cross-tier weighting objective. The incremental placement is not legalization;
normal downstream per-tier legalization and routing remain required. The XY
coordinates are mapped, not copied literally, because 2D and 3D dies differ.
A fresh OpenROAD run follows `ord-io` → `ord-2d-opt` → `ord-tier-partition`
→ `ord-3d-floorplan` → `ord-3d-io`. Partitioning maps the winning assignment.
Only a restart from saved partition files needs `ord-pre`. This switch leaves
Cadence IO placement and standalone PDN entry points unchanged.

With the flag disabled, the original IO/placement operations are retained and
any stale feedback handoff in the 2D results directory is removed.

`PIN3D_PARTITION_IO_POLICY=assigned` scores each IO using its TritonPart label.
`legacy` (default) groups IO on a single partition for scoring. Both estimates
are recorded in `partition.result.tcl`. The scoring choice is independent of
the feedback switch. To compare IO geometry with the same RC and score policy,
run both variants from RTL. Use the same setup as the [GCD walkthrough](gcd.md).

```bash
PIN3D_PARTITION_IO_POLICY=assigned PIN3D_PARTITION_ESTIMATE_RC=1 \
  bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D control openroad gcd
PIN3D_PARTITION_IO_POLICY=assigned PIN3D_IO_FEEDBACK=1 \
  bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D feedback openroad gcd
```

Checks without an EDA license

```sh
python3 tests/unit/test_io_feedback.py
```

Use separate variants and identical input checkpoints, clock/IO constraints,
threads, routing settings, and RC policy for the control and enabled arms.
Final timing, hold, electrical checks, DRC, tier consistency, area and power
must be compared before enabling the feature by default.
