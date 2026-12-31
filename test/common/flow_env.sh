# Sourced by the flow launchers and the one-stage wrapper.
# Both resolve the same config, experiment paths and option precedence.
flow_error() { echo "ERROR: $*" >&2; exit 1; }

check_flow_name() {
  [[ "$2" =~ ^[[:alnum:]_][[:alnum:]_.+-]*$ ]] || flow_error "invalid $1 '$2'"
}

# Share these groups between preflight and the Make command line. Validation
# runs before clean_all so an invalid switch cannot destroy an earlier run.
repair_floorplan=(SKIP_FLOORPLAN_REPAIR SKIP_FLOORPLAN_REPAIR_DESIGN SKIP_FLOORPLAN_REPAIR_TIMING)
repair_2d_opt=(SKIP_2D_OPT_REPAIR SKIP_2D_OPT_REPAIR_DESIGN SKIP_2D_OPT_REPAIR_TIMING SKIP_2D_OPT_REPAIR_TIE_FANOUT)
repair_design_opt=(SKIP_DESIGN_OPT_REPAIR SKIP_DESIGN_OPT_REPAIR_DESIGN SKIP_DESIGN_OPT_REPAIR_TIMING SKIP_DESIGN_OPT_REPAIR_TIE_FANOUT)
repair_owner=(SKIP_CTS_OWNER_REPAIR SKIP_CTS_OWNER_REPAIR_CLOCK_INVERTERS
              SKIP_CTS_OWNER_REPAIR_CLOCK_NETS SKIP_CTS_OWNER_REPAIR_TIMING)
repair_post=(SKIP_CTS_POST_REPAIR SKIP_CTS_POST_REPAIR_CLOCK_NETS SKIP_CTS_POST_REPAIR_TIMING)
repair_grt=(SKIP_GRT_REPAIR SKIP_GRT_REPAIR_DESIGN SKIP_GRT_REPAIR_TIMING SKIP_GRT_REPAIR_SETUP SKIP_GRT_REPAIR_HOLD)
repair_drt=(SKIP_DRT_REPAIR SKIP_DRT_REPAIR_PDN_VIAS SKIP_DRT_REPAIR_ANTENNAS)
repair_3d_dp=(SKIP_3D_DP_REPAIR SKIP_3D_DP_REPAIR_TIMING SKIP_3D_DP_REPAIR_TIE_FANOUT)
repair_3d_cts=(SKIP_CTS_3D_REPAIR SKIP_CTS_3D_REPAIR_CLOCK_INVERTERS SKIP_CTS_3D_REPAIR_CLOCK_NETS
               SKIP_CTS_3D_REPAIR_TIMING SKIP_CTS_3D_REPAIR_HOLD)

# Check explicit route settings before the full launcher can clean a variant.
# The router also validates the settings resolved from design/platform files.
check_f3dgr_switches() {
  local mode=${F3DGR_MODE-joint} drt=split repair=0
  if [[ "$mode" == joint ]]; then
    if [[ "${ENABLEMENT:-}" != asap7_nangate45_3D ]]; then drt=stack; fi
    if [[ "${SKIP_GRT_REPAIR:-0}" != 1 ]]; then repair=1; fi
  fi
  repair=${F3DGR_REPAIR-$repair}
  case "$mode" in
    fixed|joint) ;;
    *) flow_error "F3DGR_MODE must be fixed or joint" ;;
  esac
  case "${F3DGR_DRT_MODE-$drt}" in
    split|stack) ;;
    *) flow_error "F3DGR_DRT_MODE must be split or stack" ;;
  esac
  [[ "${F3DGR_METAL_SHARING-0}" =~ ^[01]$ ]] || flow_error "F3DGR_METAL_SHARING must be 0 or 1"
  if [[ "${F3DGR_METAL_SHARING-0}" == 1 && "$mode" != joint ]]; then
    flow_error "F3DGR_METAL_SHARING=1 requires F3DGR_MODE=joint"
  fi
  [[ "$repair" =~ ^[01]$ ]] || flow_error "F3DGR_REPAIR must be 0 or 1"
  [[ "${F3DGR_INCREMENTAL-0}" =~ ^[01]$ ]] || flow_error "F3DGR_INCREMENTAL must be 0 or 1"
  if [[ "${F3DGR_INCREMENTAL-0}" == 1 ]]; then
    [[ "$repair" == 1 ]] || flow_error "F3DGR_INCREMENTAL requires F3DGR_REPAIR=1"
  fi
  if [[ "$repair" == 1 ]]; then
    [[ "$mode" == joint ]] || flow_error "F3DGR_REPAIR requires F3DGR_MODE=joint"
    [[ "${SKIP_GRT_REPAIR:-0}" != 1 ]] || flow_error "F3DGR_REPAIR conflicts with SKIP_GRT_REPAIR=1"
  fi
  [[ "${F3DGR_MAX_DRC-0}" == 0 ]] || flow_error "F3DGR requires F3DGR_MAX_DRC=0"
  [[ "${NUM_CORES-1}" =~ ^([1-9]|[12][0-9]|3[0-2])$ ]] || flow_error "F3DGR needs 1 to 32 threads"
}

check_repair_switches() {
  local name value
  [[ "${MAX_FANOUT_2D:-32}" =~ ^(0|[1-9][0-9]*)$ ]] || flow_error "MAX_FANOUT_2D must be a non-negative integer"
  for name in "${repair_floorplan[@]}" "${repair_2d_opt[@]}" SKIP_2D_OPT_REPAIR_POST_DP "${repair_design_opt[@]}" \
              "${repair_owner[@]}" "${repair_post[@]}" "${repair_grt[@]}" "${repair_drt[@]}" \
              "${repair_3d_dp[@]}" "${repair_3d_cts[@]}"; do
    [[ "${!name:-0}" =~ ^[01]$ ]] || flow_error "$name must be 0 or 1"
  done
  # Older design and experiment settings also accept text booleans.
  for name in SKIP_INCREMENTAL_REPAIR CTS3D_SKIP_INCREMENTAL_REPAIR SKIP_CTS_REPAIR_TIMING \
              SKIP_ANTENNA_REPAIR_POST_DRT OPENROAD_CTS_REPAIR_CLOCK_INVERTERS \
              OPENROAD_CTS_REPAIR_CLOCK_NETS_IN_CTS OPENROAD_CTS_OWNER_REPAIR_CLOCK_NETS \
              OPENROAD_OPT_LG_ENABLE_REPAIR_DESIGN OPENROAD_OPT_LG_ENABLE_TIE_FANOUT \
              ENABLE_HOLD_REPAIR; do
    [[ -n "${!name:-}" ]] || continue
    value=$(printf '%s' "${!name}" | tr '[:upper:]' '[:lower:]')
    [[ "$value" =~ ^[[:space:]]*(0|1|on|off|true|false|yes|no|enabled|disabled)[[:space:]]*$ ]] ||
      flow_error "$name must be a boolean"
  done
}

init_flow() {
  ENABLEMENT=$1
  FLOW_VARIANT=$2
  USE_FLOW=$3
  DESIGN_NICKNAME=$4
  check_flow_name enablement "$ENABLEMENT"
  check_flow_name variant "$FLOW_VARIANT"
  check_flow_name design "$DESIGN_NICKNAME"
  [[ "${TIMING_DRIVEN_ROUTING-1}" =~ ^[01]$ ]] || flow_error "TIMING_DRIVEN_ROUTING must be 0 or 1"
  if [[ "$USE_FLOW" == openroad ]]; then check_repair_switches; fi

  cd "$(dirname "${BASH_SOURCE[0]}")/../.."
  source ./env.sh
  DESIGN_CONFIG_2D="designs/$ENABLEMENT/$DESIGN_NICKNAME/config2d.mk"
  DESIGN_CONFIG_3D="designs/$ENABLEMENT/$DESIGN_NICKNAME/config.mk"
  export USE_FLOW DESIGN_NICKNAME FLOW_VARIANT DESIGN_DIMENSION=3D
  export WORK_HOME=. WORK_PLATFORM="$ENABLEMENT"
  local run_dir="$ENABLEMENT/$DESIGN_NICKNAME/$FLOW_VARIANT"
  export LOG_DIR="./logs/$run_dir" OBJECTS_DIR="./objects/$run_dir"
  export REPORTS_DIR="./reports/$run_dir" RESULTS_DIR="./results/$run_dir"
}

run_make() {
  local target=$1 config=$DESIGN_CONFIG_3D name
  local -a options=() overrides=()
  # Inspect each half in its own Make process, just like a real run.
  if [[ "$target" == ord-show-config || "$target" == cds-show-config ]]; then
    [[ -f "$DESIGN_CONFIG_2D" ]] || flow_error "missing design config $DESIGN_CONFIG_2D"
    make "DESIGN_CONFIG=$DESIGN_CONFIG_2D" "DESIGN_NICKNAME=$DESIGN_NICKNAME" \
      "FLOW_VARIANT=$FLOW_VARIANT" "$target" || return $?
    # Continue with the 3D config and the same overrides as the stage.
  fi
  case "$target" in
    ord-synth|ord-floorplan|ord-io|ord-2d-opt|ord-preplace|ord-tier-partition|ord-test-partition|ord-3d-flow-2dpart|\
    ord-2d_flow|ord-coarse-partition|ord-3dsyn-handoff|\
    cds-synth|cds-floorplan|cds-io|cds-2d-opt|cds-preplace|cds-2d_flow|cds-tier-partition|cds-3d-flow-2dpart|cds-coarse-synth|\
    cds-coarse-partition|cds-per-tier-synth|cds-3dsyn-handoff) config=$DESIGN_CONFIG_2D ;;
  esac
  [[ -f "$config" ]] || flow_error "missing design config $config"

  options=("DESIGN_CONFIG=$config" "DESIGN_NICKNAME=$DESIGN_NICKNAME" "FLOW_VARIANT=$FLOW_VARIANT")
  # Aggregate Make targets inherit the same command-line overrides as their
  # individual steps. Unset options leave design/platform defaults in effect.
  local -a physical_synth=("${repair_2d_opt[@]}" MAX_FANOUT_2D SKIP_2D_OPT_REPAIR_POST_DP)
  local -a frontend=("${repair_floorplan[@]}" "${physical_synth[@]}")
  local -a partition=(PIN3D_IO_FEEDBACK PIN3D_PARTITION_IO_POLICY PIN3D_PARTITION_ESTIMATE_RC
                      PAR_BAL_ITERATION PAR_SEED PAR_JOBS TIER_PARTITION_ARGS)
  local -a tier_policy=(PIN3D_ALLOW_NET_FLOW TIER_ALLOW_NET PIN3D_INACTIVE_TIER_DONT_TOUCH)
  local -a gp=(PIN3D_GP_TIMING_DRIVEN PIN3D_GP_PENALTY GLOBAL_PLACE_ARGS OUTER_ITERATIONS ORD_PARTITION_INPUT)
  local -a legacy_opt=(OPENROAD_OPT_LG_ENABLE_REPAIR_DESIGN OPENROAD_OPT_LG_ENABLE_TIE_FANOUT)
  local -a opt=("${tier_policy[@]}" DESIGN_OPT_IMPROVE_ARGS DESIGN_OPT_DPL_ARGS PIN3D_LOCAL_TREE_ENABLE
                DESIGN_OPT_REMOVE_BUFFERS DESIGN_OPT_CAP_MARGIN DESIGN_OPT_SLEW_MARGIN
                DESIGN_OPT_INIT_CAP_MARGIN DESIGN_OPT_INIT_SLEW_MARGIN
                DESIGN_OPT_SETUP_MARGIN_PCT DESIGN_OPT_POST_SETUP_MARGIN_PCT
                DESIGN_OPT_RECOVER_POWER DESIGN_OPT_RECOVER_POWER_ITERS
                REPAIR_DESIGN_ARGS CAP_MARGIN SLEW_MARGIN SETUP_SLACK_MARGIN TNS_END_PERCENT
                "${repair_design_opt[@]}" "${legacy_opt[@]}")
  local -a owner=(CTS_ARGS CTS_DPL_ARGS "${repair_owner[@]}" OPENROAD_CTS_REPAIR_CLOCK_INVERTERS
                  OPENROAD_CTS_REPAIR_CLOCK_NETS_IN_CTS OPENROAD_CTS_OWNER_REPAIR_CLOCK_NETS)
  local -a receive=(CTS_POST_DPL_ARGS "${repair_post[@]}" SKIP_CTS_REPAIR_TIMING)
  local -a grt=(TIMING_DRIVEN_ROUTING GLOBAL_ROUTE_ARGS "${repair_grt[@]}" SKIP_INCREMENTAL_REPAIR)
  local -a drt=(DETAILED_ROUTE_ARGS "${repair_drt[@]}" SKIP_ANTENNA_REPAIR_POST_DRT MAX_REPAIR_ANTENNAS_ITER_DRT)
  local -a f3dgr=(ROUTE_BACKEND F3DGR_MODE F3DGR_METAL_SHARING F3DGR_REPAIR F3DGR_INCREMENTAL F3DGR_DRT_MODE
                   F3DGR_EXE F3DGR_JOINT_OPENROAD F3DGR_STACK_OPENROAD F3DGR_CHECK_OPENROAD
                   ORFS_DIR F3DGR_FLUTE_DIR F3DGR_WORK_ROOT F3DGR_BOTTOM_GCELL_UM F3DGR_TOP_GCELL_UM
                   OPENROAD_EXE OPENROAD_PYTHON_EXE PYTHON_EXE NUM_CORES RCX_RULES
                   F3DGR_PROFILE F3DGR_MAX_DRC F3DGR_DRT_ITERATIONS
                   DETAILED_ROUTE_END_ITERATION DB_PROCESS_NODE OR_K PRE_GLOBAL_ROUTE_TCL POST_DETAIL_ROUTE_TCL)
  case "$target" in
    cds-floorplan|cds-io|cds-2d-opt|cds-preplace|cds-3d-flow-2dpart)
      overrides=(CDS_PREPLACE_FLOORPLAN_ARGS CDS_2D_OPT_ARGS CDS_2D_OPT_PLACE_ARGS CDS_PREPLACE_ARGS
                 SKIP_CDS_2D_OPT_REPAIR SKIP_CDS_PREPLACE_REPAIR SKIP_2D_OPT_REPAIR) ;;
    cds-2d_flow)
      overrides=(CDS_2D_OPT_ARGS CDS_2D_OPT_PLACE_ARGS CDS_CTS_ARGS TIMING_DRIVEN_ROUTING DETAILED_ROUTE_END_ITERATION
                 SKIP_CDS_2D_OPT_REPAIR SKIP_CDS_CTS_OWNER_REPAIR SKIP_CDS_POSTROUTE_REPAIR) ;;
    cds-global-place*|cds-place-init)
      overrides=(OUTER_ITERATIONS CDS_PLACE_MODE_ARGS CDS_INITIAL_PLACE_ARGS CDS_GLOBAL_PLACE_ARGS CDS_GLOBAL_PLACE_NO_REPAIR_ARGS
                 SKIP_CDS_INITIAL_PLACE_REPAIR SKIP_CDS_GLOBAL_PLACE_REPAIR
                 "${tier_policy[@]}") ;;
    cds-design-opt)
      overrides=(CDS_PLACE_MODE_ARGS CDS_DESIGN_OPT_ARGS CDS_CTS_RECEIVE_ROOTS CTS_LAYER
                 SKIP_CDS_DESIGN_OPT_REPAIR SKIP_CDS_DESIGN_OPT_REPAIR_DESIGN
                 "${tier_policy[@]}") ;;
    cds-place-macro-upper|cds-place-macro-bottom) overrides=(CDS_MACRO_PLACE_ARGS) ;;
    cds-3d-floorplan) overrides=(CDS_FLOORPLAN_ARGS CDS_RDL_LAYERS) ;;
    cds-3d-pdn-only) overrides=(CDS_PDN_BOTTOM_TCL CDS_PDN_UPPER_TCL CDS_GENERATE_VIAS) ;;
    cds-cts|cds-cts-owner-tree|cds-cts-receive-opt|cds-cts-finalize)
      overrides=(CTS_LAYER PIN3D_ALLOW_NET_FLOW TIER_ALLOW_NET CDS_PLACE_MODE_ARGS CDS_CTS_SPEC_ARGS CDS_CTS_ARGS
                 CDS_CTS_OWNER_OPT_ARGS CDS_CTS_RECEIVE_OPT_ARGS SKIP_CDS_CTS_OWNER_REPAIR
                 SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS SKIP_CDS_CTS_RECEIVE_REPAIR) ;;
    cds-route|cds-route-only|cds-tiered-postroute-eco|cds-postroute-receive|cds-postroute-owner|cds-postroute-finalize)
      overrides=(CTS_LAYER "${tier_policy[@]}" CDS_ROUTE_ARGS TIMING_DRIVEN_ROUTING CDS_ROUTE_SI_DRIVEN
                 CDS_ROUTE_USE_AUTO_VIA DETAILED_ROUTE_END_ITERATION CDS_PIN_ACCESS
                 CDS_PIN_ACCESS_PROFILE CDS_PIN_ACCESS_ITERATIONS CDS_PIN_ACCESS_ROUTE_ARGS
                 CDS_PIN_ACCESS_REROUTE_CLOCKS CDS_ROUTE_DRC_ECO SKIP_CDS_ROUTE_REPAIR
                 CDS_POSTROUTE_OPT_ARGS SKIP_CDS_POSTROUTE_REPAIR) ;;
    cds-restore) overrides=(CDS_SI_AWARE) ;;
    cds-final) overrides=(CDS_SI_AWARE CDS_FINAL_RC_MODE CDS_FINAL_SPEF) ;;
    ord-floorplan|ord-3dsyn-handoff) overrides=("${repair_floorplan[@]}") ;;
    ord-io|ord-3d-io) overrides=(PIN3D_IO_FEEDBACK) ;;
    ord-2d-opt) overrides=("${physical_synth[@]}") ;;
    ord-preplace) overrides=("${frontend[@]}" PIN3D_IO_FEEDBACK) ;;
    ord-tier-partition|cds-tier-partition) overrides=("${partition[@]}") ;;
    ord-test-partition) overrides=("${partition[@]}" PAR_FIXED_SEED PAR_SEEDS_PER_POINT PAR_LOG_ONLY) ;;
    ord-coarse-partition) overrides=("${repair_floorplan[@]}" PIN3D_IO_FEEDBACK PIN3D_PARTITION_IO_POLICY PIN3D_PARTITION_ESTIMATE_RC) ;;
    ord-3d-flow-2dpart) overrides=("${frontend[@]}" "${partition[@]}") ;;
    ord-place-macro-*) overrides=(RTLMP_ARGS PIN3D_MACRO_PLACER) ;;
    ord-3d-pdn-only*) overrides=(PDN_ARGS) ;;
    ord-global-place|ord-check-global-place) overrides=("${gp[@]}") ;;
    ord-legalize) overrides=(LEGALIZE_ARGS) ;;
    ord-design-opt|ord-check-design-opt) overrides=("${opt[@]}") ;;
    ord-show-config|ord-check-placement) overrides=("${gp[@]}" "${opt[@]}") ;;
    ord-placement) overrides=("${gp[@]}" LEGALIZE_ARGS "${opt[@]}") ;;
    ord-cts) overrides=("${tier_policy[@]}" "${owner[@]}") ;;
    ord-cts-post) overrides=("${tier_policy[@]}" "${receive[@]}") ;;
    ord-route-global) overrides=("${tier_policy[@]}" "${grt[@]}" REPAIR_DESIGN_ARGS) ;;
    ord-route-detail) overrides=("${drt[@]}") ;;
    ord-route|ord-route-3d-cts|ord-route-f3dgr|ord-f3dgr-guides|ord-check-f3dgr)
      overrides=("${tier_policy[@]}" "${grt[@]}" REPAIR_DESIGN_ARGS "${drt[@]}" "${f3dgr[@]}")
      if [[ "$target" == ord-route-3d-cts ]]; then overrides+=(CTS3D_SKIP_INCREMENTAL_REPAIR); fi ;;
    ord-final)
      overrides=(RCX_ARGS)
      if [[ "${ROUTE_BACKEND:-native}" == f3dgr ]]; then
        overrides+=(ROUTE_BACKEND OPENROAD_EXE F3DGR_CHECK_OPENROAD RCX_RULES)
      fi ;;
    ord-detail-place-3d) overrides=("${tier_policy[@]}" "${repair_3d_dp[@]}" "${legacy_opt[@]}") ;;
    ord-cts-3d) overrides=("${repair_3d_cts[@]}" SKIP_CTS_REPAIR_TIMING ENABLE_HOLD_REPAIR CTS_REUSE_TIMING_GRAPH) ;;
    ord-legalize-upper|ord-legalize-bottom)
      overrides=(SKIP_DESIGN_OPT_REPAIR SKIP_DESIGN_OPT_REPAIR_TIMING SKIP_DESIGN_OPT_REPAIR_TIE_FANOUT
                 PIN3D_LOCAL_TREE_ENABLE "${tier_policy[@]}" "${legacy_opt[@]}") ;;
    ord-2d_flow)
      overrides=("${repair_2d_opt[@]}" "${legacy_opt[@]}" CTS_ARGS SKIP_CTS_OWNER_REPAIR
                 SKIP_CTS_OWNER_REPAIR_CLOCK_INVERTERS SKIP_CTS_OWNER_REPAIR_CLOCK_NETS
                 "${repair_post[@]}" SKIP_CTS_REPAIR_TIMING "${grt[@]}" REPAIR_DESIGN_ARGS "${drt[@]}") ;;
    ord-3d-flow)
      overrides=(PIN3D_IO_FEEDBACK RTLMP_ARGS PIN3D_MACRO_PLACER PDN_ARGS
                 "${gp[@]}" LEGALIZE_ARGS "${opt[@]}"
                 "${owner[@]}" "${receive[@]}" "${grt[@]}" "${drt[@]}" "${f3dgr[@]}" RCX_ARGS) ;;
  esac
  if [[ "$target" == cds-3d-flow-2dpart ]]; then overrides+=("${partition[@]}"); fi
  for name in "${overrides[@]-}"; do
    if [[ -n "${name}" && -n "${!name+x}" ]]; then
      options+=("${name}=${!name}")
    fi
  done
  echo "[run] make DESIGN_CONFIG=$config FLOW_VARIANT=$FLOW_VARIANT $target"
  make "${options[@]}" "$target"
}

# Check the merged design, platform and command-line settings before either
# a fresh OpenROAD run or a partition import can remove an existing variant.
clean_openroad_variant() {
  run_make ord-check-placement || return $?
  if [[ "${ROUTE_BACKEND:-native}" == f3dgr ]]; then
    run_make ord-check-f3dgr || return $?
  fi
  run_make clean_all
}

# Both 3D mappers consume the same partition, DEF, Verilog and source SDC.
# Validate all required inputs before changing the destination variant.
prepare_partition() {
  local reuse=$1 src="$RESULTS_DIR" file scratch
  local stem=${ORD_PARTITION_INPUT:-2_3_physical_synth}
  if [[ -n "$reuse" ]]; then
    check_flow_name source_variant "$reuse"
    src="./results/$ENABLEMENT/$DESIGN_NICKNAME/$reuse"
    [[ "$reuse" != "$FLOW_VARIANT" && ! "$src" -ef "$RESULTS_DIR" ]] ||
      flow_error "source and destination must be different variants"
  fi
  # Pre-Union runs published the optimized design at 2_2. Never silently
  # pick up raw IO after an interrupted physical synthesis.
  if [[ -z "${ORD_PARTITION_INPUT:-}" && ! -e "$src/$stem.def" && ! -e "$src/$stem.v" &&
        ! -e "$src/2_1_floorplan.sdc" && ! -e "$src/2_1_floorplan.def" &&
        ! -e "$src/$stem.incomplete" && ! -e "$src/$stem" ]]; then
    stem=2_2_floorplan_io
  fi
  check_flow_name ORD_PARTITION_INPUT "$stem"
  for file in 1_synth "$stem" partition; do
    [[ ! -e "$src/$file.incomplete" ]] || flow_error "incomplete $file in $src"
  done
  export ORD_PARTITION_INPUT="$stem"
  local -a required=(1_synth.sdc "$stem.def" "$stem.v" partition.txt)
  local -a optional=(1_synth.v partition.result.tcl partition.simple_plan.txt)
  if [[ "${PIN3D_IO_FEEDBACK:-0}" == 1 ]]; then
    required+=(io_feedback_assignment.list)
  else
    optional+=(io_feedback_assignment.list)
  fi
  for file in "${required[@]}"; do
    [[ -f "$src/$file" && -s "$src/$file" ]] || flow_error "missing or empty $src/$file"
  done
  echo "[run] partition source $src ($stem)"
  [[ -n "$reuse" ]] || return 0

  # Preserve each launcher's cleanup contract. Cadence retains unrelated
  # logs and results. In both flows replace symlinks without following them.
  if [[ "$USE_FLOW" == openroad ]]; then clean_openroad_variant; fi
  mkdir -p "$RESULTS_DIR"
  scratch=$(mktemp -d -- "$RESULTS_DIR/.partition.XXXXXXXX")
  for file in "${required[@]}" "${optional[@]}"; do
    if [[ -f "$src/$file" ]]; then cp -L -- "$src/$file" "$scratch/$file"; fi
  done
  touch "$RESULTS_DIR/partition.incomplete"
  for file in "${required[@]}" "${optional[@]}"; do
    if [[ -f "$scratch/$file" ]]; then
      [[ ! -d "$RESULTS_DIR/$file" ]] || flow_error "unexpected directory $RESULTS_DIR/$file"
      mv -f -- "$scratch/$file" "$RESULTS_DIR/"
    else
      rm -f -- "$RESULTS_DIR/$file"
    fi
  done
  rmdir "$scratch"
  # A retained native database cannot describe a newly imported netlist.
  # cds-tier-partition can rebuild it from this pair for a new sweep.
  if [[ -f "$RESULTS_DIR/$stem.odb" || -L "$RESULTS_DIR/$stem.odb" ]]; then
    local previous
    previous=$(mktemp "$RESULTS_DIR/$stem.odb.previous.XXXXXXXX")
    mv -f -- "$RESULTS_DIR/$stem.odb" "$previous"
  fi
  rm -f -- "$RESULTS_DIR/1_synth.incomplete" "$RESULTS_DIR/$stem.incomplete" "$RESULTS_DIR/partition.incomplete"
}
