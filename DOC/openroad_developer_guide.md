# Adding an OpenROAD stage

For external executables, start with the [portable DEF, Verilog and SDC interface](stage_exchange.md). The example below is for an in-process OpenROAD extension.


Use the [stage map](openroad_3d_cooptimization_strategy.md#stage-map) to find the upstream checkpoint and its first downstream reader. Start with a separate Make target and a new experiment variant so the existing flow remains reproducible.

## Expose the algorithm to Tcl

Implement the algorithm in OpenROAD Research as a command operating on the current database. Export its Tcl arguments, check the command in the installed executable, and keep project-specific filenames out of C++. The stage script owns loading, reporting and publication.

## Write the main Tcl

Use [legalize_3d.tcl](../scripts_openroad/legalize_3d.tcl) for a two-die placement pass or [global_route.tcl](../scripts_openroad/global_route.tcl) for a full-stack operation. The following example adds a placement-only experiment immediately after GP. Replace `my_cpp_command` with your registered command.

```tcl
# my_stage.tcl (ord-my-stage)
# Input:  3_global_place.odb/.sdc
# Output: 3_my_stage.odb/.sdc with unchanged timing constraints
# MY_STAGE_ARGS appends native command options.

source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl

set RESULTS_DIR [_get RESULTS_DIR]
set ODB_IN  [file join $RESULTS_DIR 3_global_place.odb]
set SDC_IN  [file join $RESULTS_DIR 3_global_place.sdc]
set ODB_OUT [file join $RESULTS_DIR 3_my_stage.odb]
set SDC_OUT [file join $RESULTS_DIR 3_my_stage.sdc]
set extra_args [get_env_args MY_STAGE_ARGS]

load_design $ODB_IN $SDC_IN "Placement experiment"
log_cmd my_cpp_command {*}$extra_args

log_cmd write_db $ODB_OUT
file copy -force $SDC_IN $SDC_OUT
exit
```

- Put stage-local sequencing, pass order and native options in this file. Use named flags and Tcl lists. Document whether a nonempty option replaces or extends the defaults.
- Put reusable computations in helpers. Keep process-specific layer, site and cell names in platform settings. Put design overrides in the design config.
- Use the real input type. An ODB retains routing and pin-access information unavailable in a DEF. If your command changes constraints, write the updated SDC. Stages that preserve constraints can copy the input SDC verbatim, including embedded Tcl.
- For local operations use [tier_view.tcl](../scripts_openroad/tier_view.tcl). Restore temporary status, locks, master types and placement halos before writing a full-stack checkpoint. Capture per-die images after each pass. Report phase metrics via [report_metrics.tcl](../scripts_openroad/report_metrics.tcl).
- Publish only after the stage's checks succeed. For a rerunnable step with a downstream consumer, decide how the consumer can reject stale output after a failure. See the GRT incomplete marker.
- Default stages use explicit paths. The old handoff registry supports compatibility flows.

## Register the Make target

Add the target near its neighbors in the [Makefile](../Makefile). Make exports the selected options, creates the experiment directories and publishes the command log. Follow [configuration and overrides](openroad_3d_cooptimization_strategy.md#configuration-and-overrides) for per-case tuning. Include public knobs in the appropriate section of [show_config.tcl](../scripts_openroad/show_config.tcl). Use `resolve_repair_switch` for inspection and the logging wrappers `stage_skip_repair` and `repair_step_skipped` in the actual stage.

```make
export MY_STAGE_ARGS ?=

.PHONY: ord-my-stage
ord-my-stage:
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_my_stage.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/my_stage.tcl)
```

Run the isolated command on a variant with a valid GP checkpoint.

```bash
bash test/common/run_stage.sh nangate45_3D experiment openroad gcd ord-my-stage
```

The sample writes a new stem. To measure downstream effects, explicitly select that stem as the legalization input in the experimental path. Verify the loaded filename in the next stage's log. Otherwise legalization will keep using `3_global_place.odb`.

## Integrate and verify

1. Update [flow_env.sh](../test/common/flow_env.sh) for a 2D config or stage-specific command-line overrides. The default config for new steps is `config.mk`.
2. If the stage becomes a default step, update both the ordered [launcher](../test/openroad/ORD_3D_NEW_FLOW.sh) and its aggregate Make rule. Add GUI checkpoint paths to [gui_checkpoint.tcl](../test/common/gui_checkpoint.tcl) and update the stage map.
3. Test a single target, `START_FROM`, and a full run in separate variants. Check the output paths, actual commands, stage images and final summary. Cover one small case and a macro design before adopting a new algorithm.
4. Compare designs with the same technology, constraints, initial partition, thread count and RC policy. Record WNS, TNS, electrical and DRC violations, area, wire length, inter-tier nets and physical HB vias. Inspect the compact summary first. Use `PIN3D_METRIC_REPORT_MODE=full` for net-by-net diagnostics.

Use [GCD](gcd.md) as the first end-to-end test. Run the unmodified flow once, then fork at the last unchanged checkpoint. Check the command log and the new output, rerun its consumers and inspect `6_finish.rpt` and `5_route_drc_count.txt`. GCD has no hard macros. Changes to macro fixing, halos, blockages or row reconstruction need a separate test with macros on both tiers.

From the repository root, run the launcher tests and OpenROAD fixtures after changing orchestration or physical state.

```bash
python3 -m unittest discover -s tests/unit
source ./env.sh
OPENROAD="$(realpath "$OPENROAD_EXE")" bash test/openroad/tier_route/run.sh
```
