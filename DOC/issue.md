# Known Issues

Some archived runs below used an experimental buffering step after IO. Current flows go directly from IO to macro placement. Regenerate the IO checkpoint from the 3D floorplan before reusing those runs.

## Archived macro runs with extra top routing layers

Some older Innovus macro runs failed during routing with an experimental
technology view that added two routing layers above the upper die. The
current heterogeneous platform uses a shared 16-layer view. Regenerate
checkpoints with the [current stack](RC-evaluation-policy.md#platform-selection)
before comparing routing results. The ASAP7 bonding-interface RDLs are
independent of the retired top layers.

## Cadence Legacy Route Can Create Large DRC Regressions After `routeDesign`

### Summary

In the Cadence legacy route flow, applying:

- `apply_tier_policy [cts_owner_tier] -fixlib 1 -allow_net $effective_allow_net`

after `routeDesign`, and then running:

- `optDesign -postRoute -outDir $REPORTS_DIR -prefix route_legacy`

can introduce a large DRC regression.

This is currently treated as a flow issue in the legacy route sequence, not as
a normal expectation of the route stage.

### Affected Scope

- Cadence flow
- legacy single-stage route:
  - `cds-route`
- script:
  - [innovus_3d_route.tcl](../scripts_cadence/innovus_3d_route.tcl)

### Symptom

The route stage completes, but final DRC is much worse than the pure route
stage expectation.

Observed example:

- [final_summary.txt](logs/asap7_3D/swerv_wrapper/cadence_route_legacy_cmp/final_summary.txt)
  - `DRC Violations = 50466`

The corresponding route log shows that the legacy flow explicitly runs
owner-tier postRoute optimization after `routeDesign`:

- [5_route.log](logs/asap7_3D/swerv_wrapper/cadence_route_legacy_cmp/5_route.log)
  - `Running optDesign -postRoute ...`

### Current Interpretation

The suspected mechanism is:

- `routeDesign` finishes on one routed topology
- `apply_tier_policy` is then re-applied after route
- this changes optimization legality / allowed cell usage / row policy late in
  the flow
- `optDesign -postRoute` then perturbs the routed design under a different
  policy than the one used during the actual route stage

This late policy switch is currently considered unsafe for DRC stability.

### Current Workaround

Prefer either:

- pure route-only flow for cleaner routing behavior
- or staged postRoute flow with explicit receive/owner separation

Avoid using the legacy postRoute step as the baseline for DRC-sensitive
comparison until this interaction is better controlled.

## OpenROAD ariane133 Has CTS and Pin-Access Blockers

Historical note: `ariane133` has been removed from the `pesudo-3d` case
collection. The observations below describe earlier runs and are retained
for reference; they are not part of this branch's current regression set.

### Summary

The OpenROAD 3D flow currently has unresolved `ariane133` blockers that should
be tracked separately from the Cadence issues:

- `nangate45_3D/ariane133` fails in `ord-cts`
- `asap7_nangate45_3D/ariane133` fails in `ord-cts`
- `asap7_3D/ariane133` can reach route but fails during GRT / detailed-router
  pin access

These are treated as known OpenROAD flow blockers for the SRAM/macro-heavy
`ariane133` design.

### Affected Scope

- OpenROAD flow
- `ariane133`
- technologies:
  - `nangate45_3D`
  - `asap7_nangate45_3D`
  - `asap7_3D`

### Observed CTS Failure

The 45nm and heterogeneous ariane133 OpenROAD runs fail at `ord-cts`.

Observed logs:

- [nangate45_3D ariane133 run log](run_logs/nangate45_3D/ord/run/ariane133_run.log)
  - `make: *** [Makefile:447: ord-cts] Error 11`
  - `clk_i_regs` has about `19940` register sinks
  - CTS creates about `3562` clock buffers / clock nets before failing
- [asap7_nangate45_3D ariane133 run log](run_logs/asap7_nangate45_3D/ord/run/ariane133_run.log)
  - `make: *** [Makefile:447: ord-cts] Error 11`
  - `clk_i_regs` has about `19851` register sinks
  - CTS creates about `5122` clock buffers / clock nets before failing

Current interpretation:

- this is likely a CTS robustness / scaling / placement-legality issue in the
  OpenROAD 3D flow for ariane133
- the 45nm and mixed-tech cases should not be used as valid final OpenROAD
  ariane133 results until this CTS blocker is fixed

### Observed GRT / Pin-Access Failure

The 7nm ariane133 OpenROAD run can fail later during global route / detailed
router pin access.

Observed log:

- [asap7_3D ariane133 GRT log](logs/asap7_3D/ariane133/openroad/5_1_grt.log)
  - `DRT-0073 No access point`
  - failures are reported on SRAM pins such as `rd_out[15]`
  - affected SRAM views include `sram_asap7_16x256_1rw_upper` and corresponding
    bottom-tier views
  - the stage exits at `Error: global_route.tcl, 103 DRT-0073`

Current interpretation:

- this points to a macro/SRAM LEF pin-access or route-access geometry issue for
  the ASAP7 ariane133 macro views
- it is not expected to be solved by changing only the high-level global route
  command
- the next debug target should be the SRAM macro pin shape / access-layer setup
  in the 7nm upper and bottom LEF views

### Current Status

These OpenROAD ariane133 results should be treated as blocked:

- `nangate45_3D/ariane133`: CTS blocker
- `asap7_nangate45_3D/ariane133`: CTS blocker
- `asap7_3D/ariane133`: GRT / DRT pin-access blocker

Recommended next steps:

- isolate CTS behavior on the 45nm and heterogeneous ariane133 runs
- inspect SRAM macro pin-access geometry for the 7nm ariane133 run
- track the Cadence placement and routing failures separately
