# RC evaluation policy

## Platform selection

OpenROAD selects the technology LEF, tracks, wire RC and extraction rules
together. The three public 3D stacks enable the RCX layer-count check by
default. Innovus and OpenROAD share one technology LEF per platform.
ASAP7 uses 15 routing layers including the two orthogonal bond layers
`HBM_B` and `HBM_T`. Rebuild any older ASAP7 checkpoint that lacks these layers.

The heterogeneous platform uses the same 16-layer `asap7_nangate45_3D.lef` in
both engines. Signal routing runs from `M2` to `M2_m`. Start a fresh variant
when switching from the retired 18-layer stack. Old DEF tracks, non-default
rules and ODB checkpoints can reference absent layers.

Nangate45 uses the 19-layer `nangate45_3D.lef` in both tools. [Layer-Flip pin access](cadence_pin_access.md) reverses only the temporary
harvest stack, retaining the nine default VIA1 candidates on each tier. The
full route and evaluation use the original technology, never the reversed
view. Do not apply an original-stack QRC deck to the reversed view. Reload from
the CTS text checkpoint when changing the access policy. An older ENC
retains the technology and route saved in that database.
See [RC calibration](../platforms/rc_extract/README.md) for the input files.

An explicit `RCX_RULES` overrides the selected model. A layer count match
alone cannot establish calibration. Standalone ASAP7 and heterogeneous 2D
extraction require a matching deck supplied by the caller. The normal 2D
physical synthesis step uses placement RC.

For the Nangate45 OpenROAD front end targeting `WORK_PLATFORM=nangate45_3D`,
[stack_rc.tcl](../platforms/nangate45/stack_rc.tcl) reads the stack calibration
for the base metal and via layers and skips the mirrored tier and bond layer.
Signal and clock wire RC therefore match the destination stack. Standalone
2D runs keep `setRC.tcl`. An explicit `SET_RC_TCL` takes precedence.

## Cadence runtime and verification

Keep `PROCESS` equal to the physical platform node. Library units, physical
verification and the design configuration depend on it. Use
`bash test/common/run_stage.sh nangate45_3D gcd_cds cadence gcd cds-show-config`
to inspect both configuration files without starting Innovus.

- `CDS_RC_MODE=qrc` binds `QRC_FILE` to both RC corners. The runtime
  `CDS_PROCESS_NODE` defaults to `PROCESS`. A missing requested file is an error.
- `CDS_RC_MODE=lef` uses native approximate RC from the loaded technology
  LEF. The runtime defaults to `setDesignMode -process 45`. This setting
  leaves the physical stack, LEFs, libraries and library units unchanged.
  It can affect tool defaults beyond RC. Keep the same settings for
  comparisons and review warnings about missing resistance or capacitance.
- `cds_verify_drc` saves the current Innovus `-process` and `-node`, applies
  `PROCESS` and `CDS_DRC_NODE`, runs `verify_drc` and restores both values
  in `finally`. The default DRC node is `N7` for ASAP7 and `unspecified`
  otherwise. Resetting only `-process` can leave `N7` active. This covers
  signal and all-net PinAccess checks, pre-ECO DRC and final reporting.
- `cds-restore` uses the routed database and native extraction. `cds-final`
  reads the text checkpoint and accepts an explicitly supplied SPEF. Check
  `LOG_DIR/extraction_config.txt` and the `CMD(CDS)` lines before comparing
  results. Restore checkpoints with the same RC model used to write them.

ASAP7 3D and the heterogeneous configurations select LEF RC when no QRC
file is supplied. An explicit model must match the complete active stack.
LEF estimates are suitable for controlled experiments. Signoff requires
a validated model.

## Input-net switching power

Stage power totals include switching on primary input nets, including clock
roots. The input net ends at its loads. A buffer output already contributes
to cell switching power and is counted once.

- Innovus `cds-final` and `cds-restore` enable `-enable_input_net_power`
  before `report_power`. The `Total Input Net Switching Power` line in
  `power_Final.rpt` is already part of the total. DEF imports must reapply
  propagated clocks because the text checkpoint carries the original SDC.
- OpenROAD stage reports list `Input nets` and the native OpenSTA cell
  subtotal separately. Each uniquely driven input contributes
  `0.5 × C × V² × transitions/s` using the scene's pin and wire load and
  OpenSTA activity. The interface uses a single voltage per corner, from
  the max operating condition or the first Liberty default (bottom tier
  in the supplied 3D stacks). Check this assumption for multi-voltage IO.
  The first reported corner supplies the scalar summary and JSON metrics.

The summary and evaluation JSON keep the report units. OpenROAD uses W.
Check `Power Units` in the Innovus report (mW in the tested configurations)
before comparing tools. Regenerate earlier reports from the same routed
checkpoints when comparing clock topologies.

## Nangate45 3D

The bundled models support research comparisons, not calibrated 3D signoff.
There is no validated `NG45.tch` in this platform. The bundled `typical.captable`
is a 2D table and must not be silently applied to the mirrored 3D layer stack.

### Configuration

- `CDS_RC_MODE=lef` explicitly initializes approximate native RC corners. This is
  the Nangate45 3D default for intermediate Cadence stages and is logged as such.
- `CDS_RC_MODE=qrc QRC_FILE=/validated/model.tch` binds that file to both RC
  corners. Missing files fail instead of silently falling back to LEF RC.
- `CDS_FINAL_RC_MODE=spef` is the Nangate45 3D default for `cds-final`. It
  imports `RESULTS_DIR/6_final.spef` into both corners. Run `ord-final` first.
  A missing SPEF, or one older than its routed DEF/netlist inputs, fails.
  `CDS_FINAL_SPEF` can explicitly select another SPEF; the caller must ensure
  it belongs to the same physical design. Timestamp checks do not prove identity.
- `CDS_FINAL_RC_MODE=native` explicitly selects native extraction. Its accuracy
  depends on `CDS_RC_MODE`; native LEF extraction may assign default via values.
- `CDS_SI_AWARE=0|1` explicitly controls final Innovus SI analysis; the default is
  `1`. Do not claim physical improvement by switching SI off or changing models.
- `PIN3D_REQUIRE_RCX_LAYER_MATCH=1` checks the OpenRCX `LayerCount` against the
  loaded database routing-layer count before final artifacts are written.

Final evaluation logs include `extraction_config.txt` and
`openrcx_config.txt`. These identify model sources and analysis settings; they
are not evidence of foundry calibration. Common SPEF does not force timing
engines to agree: waveform, coupling, OCV and other settings can still differ.

## Preserving experiment controls

Run the same DEF/netlist through the old and new evaluation policies before
optimizing. Use a distinct `FLOW_VARIANT` for each experiment. The launchers
organize outputs by platform, design and variant in the flow directory. Keep clock period,
external IO delays and placement checkpoint fixed. Report setup/hold, DRC,
ERC, cell area and model/SI policy separately. Parameterize setup repair with
`SETUP_SLACK_MARGIN` rather than changing the clock or removing IO constraints.
After netlist or physical changes, reroute and regenerate SPEF.

For the [GCD example](gcd.md), check the model and the native power total before converting units.

```bash
run=nangate45_3D/gcd/gcd_demo
cat "logs/$run/openrcx_config.txt"
grep 'Total Power' "logs/$run/openroad_final_summary.txt"
ls "results/$run/6_final.spef"
```

Run the policy tests without an EDA license.

```sh
python3 tests/unit/test_rc_policy.py
```
