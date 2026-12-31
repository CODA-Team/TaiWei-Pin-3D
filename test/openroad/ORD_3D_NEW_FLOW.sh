#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: test/openroad/ORD_3D_NEW_FLOW.sh <enablement> <flow_variant> <use_flow> <design_nickname>

Arguments:
  enablement      Platform / enablement directory under designs/, such as asap7_3D or nangate45_3D
  flow_variant    Flow variant name used for logs/results/objects/reports
  use_flow        Flow selector. This launcher currently supports openroad only
  design_nickname Design nickname under designs/<enablement>/

Optional environment variables:
  SKIP_2D_PART=1          Reuse this variant from ord-pre without cleaning
  REUSE_2DPART_FROM_VARIANT=<variant>
                          Copy 1_synth.sdc, 2_3_physical_synth.def/.v, and
                          partition artifacts from an existing result variant,
                          then continue from ord-pre
  START_FROM=<target>     Resume from a Make target (e.g. ord-legalize)
  PIN3D_IO_FEEDBACK=1     Reuse 2D pin placement in 3D (requires io_feedback_assignment.list)
  PIN3D_PARTITION_IO_POLICY=legacy|assigned
                          Rank partitions with grouped IO (default) or per-port assignments
  PIN3D_PARTITION_ESTIMATE_RC=1
                          Estimate placement RC before partitioning (also on with feedback)
  PAR_SEED=N              Common seed at every balance point (default 1)
  PAR_BAL_ITERATION=N     Total balance points, one solve each (default 11)
  PAR_JOBS=N              Concurrent OpenROAD processes sharing NUM_CORES (default 2)
  TIER_PARTITION_ARGS     Additional TritonPart option/value pairs as a Tcl list
  OUTER_ITERATIONS=N      Number of routability-driven placement rounds (default: 1)
  PIN3D_GP_TIMING_DRIVEN  Timing weights without retained resizing (default 1)
  PIN3D_GP_PENALTY        Per-tier density penalty (auto or a number >= 8e-5)
  GLOBAL_PLACE_ARGS       Extra GPL options for the routability-driven passes
  PDN_ARGS, LEGALIZE_ARGS, DESIGN_OPT_IMPROVE_ARGS, DESIGN_OPT_DPL_ARGS,
  CTS_ARGS, CTS_DPL_ARGS, CTS_POST_DPL_ARGS, REPAIR_DESIGN_ARGS, RCX_ARGS
                          See each stage Tcl for option defaults and precedence
  GLOBAL_ROUTE_ARGS       Replace GRT options, retaining the platform grid unless specified
  TIMING_DRIVEN_ROUTING   Resistance-aware initial and incremental GRT (default 1, set 0 to disable)
  DETAILED_ROUTE_ARGS     Replace the default DRT tuning options
  ROUTE_BACKEND=native|f3dgr
                          Native (default) or two joint GR passes with repair, then DRT
  START_FROM=ord-route    Resume the selected backend from the 4_cts checkpoint
  F3DGR_MODE=fixed|joint  Joint timing-driven planning (default) or fixed sites
  F3DGR_METAL_SHARING=0|1
                          Allow GR to borrow metal on the other die (joint defaults to 1,
                          fixed requires 0). TritonRoute keeps the planned HBTs fixed.
  F3DGR_INCREMENTAL=0|1   Route changes after each enabled Repair phase (requires joint Repair)
  F3DGR_REPAIR=0|1        Repair and replan (joint default, unless SKIP_GRT_REPAIR=1)
  F3DGR_DRT_MODE=split|stack
                          Per die for asap7_nangate45_3D and fixed mode, otherwise one stack pass
  F3DGR_EXE               Fixed-mode CLI (default $ORFS_DIR/tools/install/OpenROAD/bin/pin3d_f3dgr)
  F3DGR_FLUTE_DIR         FLUTE tables (default $ORFS_DIR/tools/OpenROAD/src/3dgr/etc)
  OPENROAD_EXE            OpenROAD-Research with src/3dgr, stack isolation and Python
  F3DGR_JOINT_OPENROAD    Optional joint planning binary (default OPENROAD_EXE)
  F3DGR_STACK_OPENROAD    Optional stack TritonRoute binary (default OPENROAD_EXE)
  OPENROAD_PYTHON_EXE     Optional Python/OpenDB binary (default OPENROAD_EXE)
  F3DGR_CHECK_OPENROAD    Optional checker for the assembled route and ord-final
  F3DGR_BOTTOM_GCELL_UM   Bottom DRT grid pitch in microns
  F3DGR_TOP_GCELL_UM      Top DRT grid pitch in microns
                          Split sets each die independently. Stack uses the finer grid.
                          Both keep GR, HBT sites and physical tracks unchanged.
  SKIP_STAGE_IMAGES=1     Disable OpenROAD stage/final images (default: enabled)
  DISPLAY=:N              Optional X display; default batch rendering uses Qt offscreen
  NUM_CORES=N             Exported before sourcing the flow environment
  PIN3D_ALLOW_NET_FLOW    on/off, default on

Pre-CTS DesignOpt options (ord-check-design-opt validates without running OpenROAD):
  DESIGN_OPT_REMOVE_BUFFERS=0|1         Clear eligible buffers before repair (default 0)
  DESIGN_OPT_CAP_MARGIN / DESIGN_OPT_SLEW_MARGIN
                                        Electrical margins in percent (default 25/25)
  DESIGN_OPT_SETUP_MARGIN_PCT           Percent of the shortest clock period (default 4.0)
  DESIGN_OPT_RECOVER_POWER              Percent of eligible paths (0 disables, maximum 100)
  DESIGN_OPT_RECOVER_POWER_ITERS        Maximum recovery passes (default 2)
  DESIGN_OPT_INIT_CAP_MARGIN / DESIGN_OPT_INIT_SLEW_MARGIN
                                        First pass with recovery (default 10/10)
  DESIGN_OPT_POST_SETUP_MARGIN_PCT      Final setup pass with recovery (default 0.8)
  REPAIR_DESIGN_ARGS overrides CAP_MARGIN/SLEW_MARGIN, then DesignOpt defaults apply.
  SETUP_SLACK_MARGIN overrides both setup percentages in the design time unit.
  TNS_END_PERCENT sets the percentage for -repair_tns (default 100).

2D Opt fanout:
  MAX_FANOUT_2D=32        Apply before GPL, retaining tighter SDC limits. Use 0 for SDC only.

Stage repair switches (1 skips repair, 0 follows that stage's normal settings):
  SKIP_FLOORPLAN_REPAIR   Skip repair around optional 2D timing restructure
  SKIP_2D_OPT_REPAIR      Keep SDC limits and omit timing-driven GPL and all 2D Opt repairs
  SKIP_2D_OPT_REPAIR_POST_DP  Omit only the repair pass after placement improvement
  SKIP_DESIGN_OPT_REPAIR  Skip buffer removal, electrical, timing and tie repair on both dies
  SKIP_CTS_OWNER_REPAIR   Build the tree without inverter, clock-net or timing repair
  SKIP_CTS_POST_REPAIR    Skip receive-side clock-net and timing repair
  SKIP_GRT_REPAIR         Skip incremental design and timing repair after GRT
  SKIP_DRT_REPAIR         Skip antenna and PDN via repair, keep DRC and antenna checks
  SKIP_INCREMENTAL_REPAIR=0|1 is used when SKIP_GRT_REPAIR is unset.
  SKIP_GRT_REPAIR=0 explicitly enables GRT repair even when a design skips it.

Skip one operation by appending its name to the stage switch. Examples:
  SKIP_DESIGN_OPT_REPAIR_DESIGN=1       Skip buffer removal and electrical repair
  SKIP_DESIGN_OPT_REPAIR_TIMING=1       Skip pre-CTS setup and power recovery
  SKIP_DESIGN_OPT_REPAIR_TIE_FANOUT=1   Keep electrical and timing repair on both dies
  SKIP_CTS_POST_REPAIR_TIMING=1         Keep receive-side clock-net repair
  SKIP_GRT_REPAIR=0 SKIP_GRT_REPAIR_HOLD=1
                                        Run electrical and setup repair only
  SKIP_DRT_REPAIR_ANTENNAS=1            Keep the configured PDN via option
  A stage skip overrides its operation switches. All defaults and suffixes
  are listed in DOC/openroad_3d_cooptimization_strategy.md.

Pass extra options as Tcl lists, for example GLOBAL_PLACE_ARGS='-bin_grid_count 128'.
EOF
}

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  usage
  exit 0
fi
if [[ $# -ne 4 ]]; then
  usage >&2
  exit 1
fi

source "$(dirname "${BASH_SOURCE[0]}")/../common/flow_env.sh"
case "$3" in
  openroad|OpenROAD) init_flow "$1" "$2" openroad "$4" ;;
  *) flow_error "use_flow must be openroad" ;;
esac

# The same ordered list drives a full run and every resume point.
case "${ROUTE_BACKEND-native}" in
  native) route_stages=(ord-route-global ord-route-detail) ;;
  f3dgr) check_f3dgr_switches; route_stages=(ord-route-f3dgr) ;;
  *) flow_error "ROUTE_BACKEND must be native or f3dgr" ;;
esac
frontend=(
  # 2D physical synthesis and partitioning (config2d.mk)
  ord-synth
  ord-floorplan
  ord-io
  ord-2d-opt
  ord-tier-partition
)
backend=(
  # Partition already exported the mapped views. Resume can rebuild them.
  ord-3d-floorplan
  ord-3d-io
  ord-place-macro-upper
  ord-place-macro-bottom
  ord-3d-pdn-only

  # Placement, optimization, clocks, routing and final reports
  ord-global-place
  ord-legalize
  ord-design-opt
  ord-cts
  ord-cts-post
  "${route_stages[@]}"
  ord-final
)

start=${START_FROM:-}
reuse=${REUSE_2DPART_FROM_VARIANT:-}
skip=${SKIP_2D_PART:-0}
for flag in SKIP_2D_PART PIN3D_IO_FEEDBACK PIN3D_PARTITION_ESTIMATE_RC; do
  [[ "${!flag:-0}" =~ ^[01]$ ]] || flow_error "$flag must be 0 or 1"
done
case "${PIN3D_PARTITION_IO_POLICY:-legacy}" in
  legacy|assigned) ;;
  *) flow_error "PIN3D_PARTITION_IO_POLICY must be legacy or assigned" ;;
esac
[[ -f "$DESIGN_CONFIG_3D" ]] || flow_error "missing $DESIGN_CONFIG_3D"
[[ -z "$reuse" || ( -z "$start" && "$skip" == 0 ) ]] || flow_error "choose one of reuse, resume or skip"
if [[ -n "$reuse" ]]; then
  check_flow_name source_variant "$reuse"
  start=ord-pre
elif [[ "$skip" == 1 && -z "$start" ]]; then
  start=ord-pre
fi

# Resolve aggregate Make aliases to their first concrete step.
case "$start" in
  ord-3d-flow-2dpart) start=ord-synth ;;
  ord-preplace) start=ord-floorplan ;;
  ord-3d-flow) start=ord-3d-floorplan ;;
  ord-placement) start=ord-global-place ;;
  ord-route) start=${route_stages[0]} ;;
esac
# Only a partition reuse or an explicit mapping restart needs ord-pre.
if [[ "$start" == ord-pre ]]; then
  stages=(ord-pre "${backend[@]}")
else
  stages=("${frontend[@]}" "${backend[@]}")
fi
start_index=0
if [[ -n "$start" ]]; then
  while [[ "${stages[start_index]:-}" != "$start" ]]; do
    (( ++start_index < ${#stages[@]} )) || flow_error "unsupported START_FROM '$start'"
  done
fi

echo "[run] $ENABLEMENT/$DESIGN_NICKNAME/$FLOW_VARIANT"
echo "[run] stage order: ${stages[*]:start_index}"
if [[ -z "$start" ]]; then
  [[ -f "$DESIGN_CONFIG_2D" ]] || flow_error "missing $DESIGN_CONFIG_2D"
  clean_openroad_variant
elif [[ "$start" == ord-pre ]]; then
  prepare_partition "$reuse"
fi
for target in "${stages[@]:start_index}"; do
  run_make "$target"
done
echo "[run] flow completed for $ENABLEMENT/$DESIGN_NICKNAME ($FLOW_VARIANT)"
