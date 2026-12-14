# GCD on Nangate45

Run one small design from RTL to detailed routing and extraction. Then change a single stage and measure the result with the same OpenROAD reporting flow. The baseline and routing experiment use open-source tools. Only the optional Innovus comparison requires a commercial license.

[Stage map](openroad_3d_cooptimization_strategy.md#stage-map) · [GUI](../test/README.md#inspect-a-checkpoint-in-the-gui) · [Troubleshooting](issue.md)

## Run the baseline

Use the [matching research tools](../README.md#quick-start) and Bash in `TaiWei-Pin-3D/`. If you already completed `gcd_demo` in the quick start, go straight to the checks below. A fresh run clears that variant under `results/`, `logs/`, `reports/` and `objects/`.

```bash
source ./env.sh
export NUM_CORES=4
bash test/common/run_stage.sh nangate45_3D gcd_demo openroad gcd ord-show-config
bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D gcd_demo openroad gcd
```

The [2D configuration](../designs/nangate45_3D/gcd/config2d.mk) sets 60% core utilization. The [3D configuration](../designs/nangate45_3D/gcd/config.mk) sets 40%, skips incremental GRT repair and sets the detailed router's end iteration to 5. The [clock period](../designs/nangate45_3D/gcd/constraint.sdc) is 0.56 ns. Check the resolved settings before comparing runs. A shell override can supersede a case default.

## Check the result

```bash
run=nangate45_3D/gcd/gcd_demo
ls "results/$run"/6_final.{odb,def,v,sdc,spef}
cat "logs/$run/openroad_final_summary.txt"
grep -E '^(worst slack|tns max|setup violation count|hold violation count)' "reports/$run/6_finish.rpt"
cat "reports/$run/5_route_drc_count.txt"
cat "logs/$run/cross_tier_nets.summary.rpt"
ls "reports/$run/openroad_eval.json"
```

Check the launcher's exit status first. A successful run produces the final database, extracted parasitics and reports. DRC, electrical checks and timing answer separate questions. The reference run had zero routing DRC and zero reported slew, capacitance and fanout violations. Seven endpoints still violated setup. Hold had no violations.

### Inspect placement and routing

The snapshots below come from `reports/$run/images/` in the reference run. Each placement view shows one die. The congestion map shows global routing demand relative to capacity. The last view shows detailed wires in the shared stack.

| Upper die after legalization | Bottom die after legalization |
| --- | --- |
| ![Upper placement](../README.assets/gcd/3_legalize_upper.webp) | ![Bottom placement](../README.assets/gcd/3_legalize_bottom.webp) |
| **Global routing congestion** | **Detailed routing** |
| ![Congestion map](../README.assets/gcd/5_1_grt_congestion.webp) | ![Routed GCD](../README.assets/gcd/5_route_routing.webp) |

Use `--check` to resolve a checkpoint without a display. Remove it to open the GUI. GCD has no hard macros, so use a macro design as an additional test when changing halos or blockages.

```bash
bash test/common/open_gui.sh nangate45_3D gcd_demo gcd ord-design-opt --input --check
bash test/common/open_gui.sh nangate45_3D gcd_demo gcd ord-design-opt --check
bash test/common/open_gui.sh nangate45_3D gcd_demo gcd ord-route-global --check
```

## Three different counts

1. **Partition cut.** The default sweep evaluated 11 balance points with one seed and two concurrent workers. The winning point `ub2.000000` scored 63 with grouped IO (`best_cut`) and 37 with each pin assigned to its own tier (`best_assigned_cut`). Both scores describe the same partition. See `results/$run/partition.result.tcl` and the [IO policy](IO-feedback.md).
2. **Cross-tier nets.** The final netlist contained 40 distinct signal or clock nets spanning both tiers. The 54 same-tier IO nets are reported separately. Mapping, buffering and CTS can change the network after partitioning.
3. **Physical HB vias.** Detailed routing used 46 physical bond vias. The count includes regular and special wires. A routed net can cross the interface more than once. Compare logical connectivity and physical via usage separately.

## Keep the clock tree fixed

Two independent switches affect this example. `TIMING_DRIVEN_ROUTING=1` adds `-resistance_aware` to OpenROAD global routing. `SKIP_GRT_REPAIR=0` enables per-tier repair, legalization and incremental rerouting. GCD uses resistance awareness and skips repair by default.

Keep the original `gcd_demo` as the control. The following commands copy the same `4_cts` text files to three new variants and run only the backend from global routing onward. Each run stops if the destination exists.

```bash
(
  set -e
  src=results/nangate45_3D/gcd/gcd_demo
  test ! -e "$src/4_cts.incomplete"
  route_gcd_from_cts() {
    local dst=nangate45_3D/gcd/$1 root
    for root in results logs reports objects; do
      test ! -e "$root/$dst"
    done
    mkdir "results/$dst"
    cp "$src"/4_cts.{def,v,sdc} "results/$dst/"
    START_FROM=ord-route-global \
      bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D "$1" openroad gcd
    grep '^global_route -' "logs/$dst/5_1_grt.log"
    cat "logs/$dst/openroad_final_summary.txt"
  }
  TIMING_DRIVEN_ROUTING=0 SKIP_GRT_REPAIR=1 route_gcd_from_cts gcd_off
  TIMING_DRIVEN_ROUTING=0 SKIP_GRT_REPAIR=0 route_gcd_from_cts gcd_repair_only
  TIMING_DRIVEN_ROUTING=1 SKIP_GRT_REPAIR=0 route_gcd_from_cts gcd_grt_on
)
```

Check the initial command and both boundaries of each incremental reroute. Every `global_route` command should carry exactly one `-resistance_aware` flag when enabled and none when disabled.

## Compare DesignOpt

Start each arm from the same `3_legalize.{def,v,sdc}`. The [hybrid launcher](../test/common/run_hybrid.sh) copies the text files and runs the specified target. Use a new destination for each arm. Both paths publish `3_place`, then continue with OpenROAD CTS, routing, extraction and reporting.

```bash
# OpenROAD control, starting from the text handoff
bash test/common/run_hybrid.sh nangate45_3D gcd gcd_demo gcd_ord_opt ord-design-opt &&
  START_FROM=ord-cts bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D gcd_ord_opt openroad gcd
```

```bash
# Optional. Configure the licensed Innovus environment first.
bash test/common/run_hybrid.sh nangate45_3D gcd gcd_demo gcd_cds_opt cds-design-opt &&
  START_FROM=ord-cts bash test/openroad/ORD_3D_NEW_FLOW.sh nangate45_3D gcd_cds_opt openroad gcd
```

The Innovus arm runs the complete [DesignOpt stage](cadence_3d_cooptimization_strategy.md#placement-and-designopt), including tier-specific repair and `refinePlace`. Keep the other inputs and the reporting tool fixed. Changing the optimizer can change both the cell count and the cross-tier nets.

## Reference run

These runs reuse CTS checkpoints generated on TaiWei-Pin-3D `e087dfe` and use the routing settings in [`a3b4b12`](https://github.com/CODA-Team/TaiWei-Pin-3D/commit/a3b4b1255f853f67b9a13f9bf92e8c280b0e561a). The tool versions were ORFS-Research `b9f301f1d`, OpenROAD `2cbb08efe9` and Yosys `ceb1bed99` with four CPU threads. The optional DesignOpt arm used Innovus `25.12-s079_1` for that stage only. All six variants finished with zero routing DRC, zero reported electrical violations and zero hold violations. Their final constraints agreed after excluding comments and ordering. All variants used the same technology LEF and OpenRCX rules, each with its own SPEF.

| Variant | Resistance-aware GRT | GRT repair | Setup WNS / TNS (ns) | Setup endpoints failing | Wire length (µm) | Power (mW) | Cross-tier nets | HB vias |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `gcd_demo` | On | Off | −0.06 / −0.19 | 7 | 3929.39 | 2.237 | 40 | 46 |
| `gcd_off` | Off | Off | −0.04 / −0.16 | 7 | 3909.40 | 2.233 | 40 | 44 |
| `gcd_grt_on` | On | On | −0.01 / −0.06 | 7 | 4096.86 | 2.597 | 40 | 44 |
| `gcd_repair_only` | Off | On | −0.03 / −0.09 | 7 | 4062.24 | 2.566 | 40 | 44 |
| `gcd_ord_opt` | On | Off | −0.06 / −0.19 | 7 | 3929.39 | 2.237 | 40 | 46 |
| `gcd_cds_opt` | On | Off | −0.03 / −0.13 | 8 | 3514.54 | 1.972 | 41 | 44 |

Slacks are rounded to 0.01 ns. Power is converted from watts to milliwatts.

- **Routing.** The first four variants share one CTS checkpoint. With repair skipped, enabling resistance awareness changed WNS from −0.04 to −0.06 ns. With repair enabled, it improved WNS from −0.03 to −0.01 ns. All four variants still had seven failing setup endpoints. The best WNS came with the longest wires and highest power.
- **DesignOpt.** The last two variants share one legalized placement. The Innovus arm used less wire and improved worst slack while one more endpoint missed setup.

These measurements cover one design, seed and [RC policy](RC-evaluation-policy.md). Repeat both settings on your target design before selecting a routing policy.
