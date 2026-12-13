#!/usr/bin/env bash
# Run the selected designs on each platform. Each case has an independent
# log and process. Wait for every child and propagate any failure.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source test/common/flow_env.sh
(( $# >= 2 )) || flow_error "usage: $0 variant design [design...]"
variant=$1
shift
check_flow_name variant "$variant"
read -r -a platforms <<< "${PLATFORMS:-nangate45_3D asap7_3D asap7_nangate45_3D}"
for platform in "${platforms[@]}"; do check_flow_name platform "$platform"; done
for design in "$@"; do check_flow_name design "$design"; done

logs=${RUN_LOG_DIR:-run_logs/new}
mkdir -p "$logs"
pids=()
for platform in "${platforms[@]}"; do
  for design in "$@"; do
    name="cds_3d_${platform}_${design}_${variant}"
    echo "[run] $name -> $logs/$name.log"
    bash test/commercial/CDS_3D_NEW_FLOW.sh "$platform" "$variant" cadence "$design" \
      >"$logs/$name.log" 2>&1 &
    pids+=("$!")
  done
done

status=0
for pid in "${pids[@]}"; do
  wait "$pid" || status=1
done
exit "$status"
