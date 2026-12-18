#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: test/commercial/CDS_3D_NEW_FLOW.sh <enablement> <flow_variant> cadence <design_nickname>

SKIP_2D_PART=1              Reuse this variant's partition and start at cds-pre
REUSE_2DPART_FROM_VARIANT   Copy the 2D partition inputs from the named variant
START_FROM=<target>         Resume from a Make target, such as cds-design-opt or cds-cts
STOP_AFTER=<target>         Include this target, then stop (e.g. cds-design-opt)
OUTER_ITERATIONS=N          Upper/bottom GP rounds, default 1. Publish 3_legalize after checks.
NUM_CORES=N                 Innovus threads and total partition thread budget
PAR_SEED=N                  Common seed at every balance point (default 1)
PAR_BAL_ITERATION=N         Total balance points, one solve each (default 11)
PAR_JOBS=N                  Maximum concurrent partition processes (default 2)
PIN3D_ALLOW_NET_FLOW        on/off, default on. Off disables additional net locks.
TIER_ALLOW_NET              active (default), all, upper-only or bottom-only for tier-local optimization
CDS_CTS_RECEIVE_ROOTS       Optional pre-CTS pairs of clock net and receiving buffer master
SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS=1   Skip only the owner postCTS pass after CCOpt
CDS_ROUTE_TARGET            cds-route (default) or cds-tiered-postroute-eco
CDS_PIN_ACCESS             1: two-pass Layer-Flip, 0: native single pass
TIMING_DRIVEN_ROUTING       NanoRoute timing-driven routing (default 1, set 0 to disable)
SKIP_STAGE_IMAGES=1         Disable snapshots and final GUI pictures
SKIP_CDS_*_REPAIR=1         Skip optional repair in the named Cadence stage

See DOC/cadence_3d_cooptimization_strategy.md for checkpoint and option details.
USAGE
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
[[ "$3" == cadence ]] || flow_error "use_flow must be cadence"
init_flow "$1" "$2" cadence "$4"

# A restart at the ECO group also selects it in the stage list.
route_target=${CDS_ROUTE_TARGET:-cds-route}
if [[ "${START_FROM:-}" == cds-tiered-postroute-eco || "${STOP_AFTER:-}" == cds-tiered-postroute-eco ]]; then
  route_target=${CDS_ROUTE_TARGET:-cds-tiered-postroute-eco}
fi
case "$route_target" in
  cds-route|cds-tiered-postroute-eco) ;;
  *) flow_error "CDS_ROUTE_TARGET must be cds-route or cds-tiered-postroute-eco" ;;
esac

frontend=(
  cds-synth
  cds-floorplan
  cds-io
  cds-2d-opt
  cds-tier-partition
)
backend=(
  cds-3d-floorplan
  cds-3d-io
  cds-place-macro-upper
  cds-place-macro-bottom
  cds-3d-pdn-only
  cds-place-init
  cds-global-place-rounds
  cds-design-opt
  cds-cts-owner-tree
  cds-cts-receive-opt
  cds-cts-finalize
  cds-cts-logs
  "$route_target"
  cds-restore
)

start=${START_FROM:-}
reuse=${REUSE_2DPART_FROM_VARIANT:-}
skip=${SKIP_2D_PART:-0}
[[ "$skip" =~ ^[01]$ ]] || flow_error "SKIP_2D_PART must be 0 or 1"
[[ -z "${OUTER_ITERATIONS:-}" || "$OUTER_ITERATIONS" =~ ^[0-9]+$ ]] ||
  flow_error "OUTER_ITERATIONS must be a non-negative integer"
binary_switches=(
  PIN3D_INACTIVE_TIER_DONT_TOUCH
  SKIP_CDS_2D_OPT_REPAIR SKIP_CDS_PREPLACE_REPAIR
  SKIP_CDS_INITIAL_PLACE_REPAIR SKIP_CDS_GLOBAL_PLACE_REPAIR
  SKIP_CDS_DESIGN_OPT_REPAIR SKIP_CDS_DESIGN_OPT_REPAIR_DESIGN
  SKIP_CDS_CTS_OWNER_REPAIR SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS SKIP_CDS_CTS_RECEIVE_REPAIR SKIP_CDS_POSTROUTE_REPAIR
  SKIP_CDS_ROUTE_REPAIR CDS_PIN_ACCESS CDS_ROUTE_DRC_ECO CDS_PIN_ACCESS_REROUTE_CLOCKS
  CDS_ROUTE_SI_DRIVEN CDS_ROUTE_USE_AUTO_VIA CDS_GENERATE_VIAS SKIP_STAGE_IMAGES
)
for flag in "${binary_switches[@]}"; do
  [[ "${!flag:-0}" =~ ^[01]$ ]] || flow_error "$flag must be 0 or 1"
done
[[ -f "$DESIGN_CONFIG_3D" ]] || flow_error "missing $DESIGN_CONFIG_3D"
# The case wrapper also accepts an explicit start at the reuse boundary.
[[ -z "$reuse" || ( ( -z "$start" || "$start" == cds-pre ) && "$skip" == 0 ) ]] ||
  flow_error "partition reuse resumes at cds-pre and cannot combine with SKIP_2D_PART"
if [[ -n "$reuse" || ( "$skip" == 1 && -z "$start" ) ]]; then
  start=cds-pre
fi
# A fresh partition already exports mapped views. Keep the old boundary
# for restarts and imported 2D partitions that have no mapped files.
if [[ "$start" == cds-pre ]]; then
  stages=(cds-pre "${backend[@]}")
else
  stages=("${frontend[@]}" "${backend[@]}")
  if [[ "${STOP_AFTER:-}" == cds-pre ]]; then STOP_AFTER=cds-tier-partition; fi
fi

# A grouped target starts at its first pass and ends at its last pass.
stage_index() {
  local option=$1 target=$2 first last i
  case "$target" in
    cds-3d-flow-2dpart) first=cds-synth              last=cds-tier-partition ;;
    cds-preplace)       first=cds-floorplan          last=cds-2d-opt ;;
    cds-global-place)    first=cds-place-init         last=cds-global-place-rounds ;;
    staged-prects)      first=cds-global-place-rounds last=cds-global-place-rounds ;;
    cds-cts)             first=cds-cts-owner-tree     last=cds-cts-logs ;;
    *)                   first=$target                last=$target ;;
  esac
  local pass=$first
  if [[ "$option" == STOP_AFTER ]]; then pass=$last; fi
  for i in "${!stages[@]}"; do
    if [[ "${stages[i]}" == "$pass" ]]; then
      echo "$i"
      return
    fi
  done
  flow_error "unsupported $option '$target'"
}

# Resolve both boundaries before touching the destination variant.
start_index=$(stage_index START_FROM "${start:-cds-synth}")
end_index=$(stage_index STOP_AFTER "${STOP_AFTER:-cds-restore}")
(( start_index <= end_index )) || flow_error "STOP_AFTER precedes START_FROM"
selected=("${stages[@]:start_index:end_index-start_index+1}")

echo "[run] $ENABLEMENT/$DESIGN_NICKNAME/$FLOW_VARIANT"
echo "[run] stage order: ${selected[*]}"
if [[ "$start" == cds-pre ]]; then
  prepare_partition "$reuse"
elif ((start_index == 0)); then
  # Resolve both case files and reject malformed options before clean_all.
  run_make cds-show-config
  run_make clean_all
fi
for stage in "${selected[@]}"; do
  run_make "$stage"
done
echo "[run] completed through ${stages[end_index]} for $ENABLEMENT/$DESIGN_NICKNAME ($FLOW_VARIANT)"
