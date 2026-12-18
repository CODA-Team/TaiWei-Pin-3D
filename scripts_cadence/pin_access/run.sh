#!/usr/bin/env bash
# Route the upper-tier access view, then the original CTS with FIXED anchors.
set -euo pipefail
umask 077

: "${FLOW_HOME:?}" "${CADENCE_SCRIPTS_DIR:?}" "${PLATFORM_DIR:?}"
: "${RESULTS_DIR:?}" "${LOG_DIR:?}" "${REPORTS_DIR:?}" "${OBJECTS_DIR:?}"
: "${INNOVUS_EXE:?}" "${DESIGN_NAME:?}" "${LEF_FILES:?}" "${LIB_FILES:?}"
: "${MIN_ROUTING_LAYER:?}" "${MAX_ROUTING_LAYER:?}"

for name in FLOW_HOME CADENCE_SCRIPTS_DIR PLATFORM_DIR RESULTS_DIR LOG_DIR REPORTS_DIR OBJECTS_DIR; do
  path=$(realpath -m -- "${!name}")
  export "$name=$path"
done
if [[ ! "$DESIGN_NAME" =~ ^[[:alnum:]_][[:alnum:]_.+-]*$ ]]; then
  printf 'Unsupported DESIGN_NAME for ENC handoff: %s\n' "$DESIGN_NAME" >&2
  exit 1
fi
export PA_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
export PA_PYTHON="$(realpath -- "$(command -v -- "${PYTHON_EXE:-python3}")")"
# Cadence dispatches by argv[0]. Do not dereference a launcher symlink.
innovus="$(realpath -s -- "$(command -v -- "$INNOVUS_EXE")")"
if [[ ! -x "$PA_PYTHON" || ! -x "$innovus" ]]; then
  printf 'INNOVUS_EXE and PYTHON_EXE must name executable programs.\n' >&2
  exit 1
fi
profile="${CDS_PIN_ACCESS_PROFILE-$PLATFORM_DIR/pin_access/profile.json}"
export PYTHONDONTWRITEBYTECODE=1

mkdir -p -- "$RESULTS_DIR" "$LOG_DIR" "$REPORTS_DIR" "$OBJECTS_DIR"
exec 9>"$RESULTS_DIR/.layer_flip_pin_access.lock"
if ! flock -n 9; then
  printf 'Layer-Flip routing is already using %s\n' "$RESULTS_DIR" >&2
  exit 1
fi

touch "$RESULTS_DIR/5_route.incomplete"
if [[ ! -f "$profile" || ! -r "$profile" ]]; then
  printf 'CDS_PIN_ACCESS=1 requires a readable CDS_PIN_ACCESS_PROFILE: %s\n' "$profile" >&2
  exit 1
fi
profile="$(realpath -- "$profile")"
PA_WORK="$(mktemp -d -- "$OBJECTS_DIR/layer_flip_pin_access.XXXXXXXX")"
export PA_WORK
run_name="${PA_WORK##*/}"
logs="$LOG_DIR/$run_name"
report_link="$REPORTS_DIR/$run_name"
export PA_OUTPUT="$PA_WORK/output"
mkdir -- "$PA_WORK/cts" "$PA_OUTPUT" "$logs"
ln -s -- "$PA_WORK" "$report_link"
printf 'Layer-Flip artifacts %s\nNative Innovus logs %s\n' "$report_link" "$logs"
trap 'status=$?; if (( status != 0 )); then
  printf "Layer-Flip routing failed (exit %s). Logs: %s  Artifacts: %s\n" "$status" "$logs" "$report_link" >&2
fi' EXIT

for key in SKIP_CDS_ROUTE_REPAIR CDS_ROUTE_DRC_ECO CDS_PIN_ACCESS_REROUTE_CLOCKS; do
  [[ -z "${!key:-}" || "${!key}" =~ ^[01]$ ]] || { echo "$key must be 0 or 1" >&2; exit 1; }
done
for ext in def v sdc; do
  cp -- "$RESULTS_DIR/4_cts.$ext" "$PA_WORK/cts/4_cts.$ext"
done
# Optionally rebuild CTS clock wires in both private routing views.
# The actual routing LEF list can override the platform defaults.
read -r tech_lef _ <<< "$LEF_FILES"
view_args=(--tech-lef "$tech_lef")
if [[ ${CDS_PIN_ACCESS_REROUTE_CLOCKS:-0} == 1 ]]; then
  view_args+=(--reroute-clocks)
fi
"$PA_PYTHON" "$PA_SCRIPT_DIR/views.py" "$PA_WORK/cts" "$PA_WORK" "$profile" "${view_args[@]}"
if [[ -s "$PA_WORK/routing_input.def" ]]; then
  mv -- "$PA_WORK/cts/4_cts.def" "$PA_WORK/cts/original.def"
  mv -- "$PA_WORK/routing_input.def" "$PA_WORK/cts/4_cts.def"
fi

run_pass() (
  export PA_PASS="$1" PA_DEF_IN="$2" PA_V_IN="$3" PA_SDC_IN="$4"
  local stage="$5"
  local work_dir="$PA_WORK/native-$PA_PASS"
  mkdir -- "$work_dir" "$work_dir/tmp" "$work_dir/cds_tmp"
  export TMPDIR="$work_dir/tmp" CDS_TMPDIR="$work_dir/cds_tmp"
  cd -- "$work_dir"
  printf 'Innovus %s stage\n' "$PA_PASS"
  if ! "$innovus" -64 -abort_on_error -overwrite -log "$logs/$PA_PASS.log" \
      -files "$stage" </dev/null > "$logs/$PA_PASS.stdout" 2>&1 ||
      grep -Eq '^\*\*ERROR(:|[[:space:]])' "$logs/$PA_PASS.stdout" ||
      ! grep -Fxq "PIN_ACCESS_STAGE_COMPLETE $PA_PASS" "$logs/$PA_PASS.stdout"; then
    printf 'Innovus %s did not complete. See %s/%s.stdout\n' "$PA_PASS" "$logs" "$PA_PASS" >&2
    return 1
  fi
  grep -e '^CMD(CDS):' -e '^INFO(CDS): harvest ' "$logs/$PA_PASS.stdout" || true
)

flip="$PA_WORK/flip"
run_pass harvest "$flip/4_cts.def" "$flip/4_cts.v" "$flip/4_cts.sdc" "$PA_SCRIPT_DIR/harvest.tcl"
"$PA_PYTHON" "$PA_SCRIPT_DIR/anchors.py" map "$PA_WORK"

cts="$PA_WORK/cts"
run_pass route "$PA_WORK/seeded.def" "$cts/4_cts.v" "$cts/4_cts.sdc" "$CADENCE_SCRIPTS_DIR/innovus_3d_route.tcl"

# Validate the routed database snapshots before publishing the staged files.
"$PA_PYTHON" "$PA_SCRIPT_DIR/anchors.py" final "$PA_WORK"
"$PA_PYTHON" "$PA_SCRIPT_DIR/publish.py" "$PA_OUTPUT" "$RESULTS_DIR" "$OBJECTS_DIR" "$DESIGN_NAME"
rm -f -- "$RESULTS_DIR/5_route.incomplete"
for snapshot in 5_pa_harvest.png 5_pa_injected.png 5_route.png; do
  if [[ -s "$PA_WORK/$snapshot" ]]; then
    cp -- "$PA_WORK/$snapshot" "$LOG_DIR/$snapshot"
  fi
done
