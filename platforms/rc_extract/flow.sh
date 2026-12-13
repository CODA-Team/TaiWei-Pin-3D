#!/usr/bin/env bash
# Run the three calibration steps in order for each independent stack.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

variants=(asap7_3D asap7_nangate45_3D nangate45_3D)
pids=()
for variant in "${variants[@]}"; do
  (
    export FLOW_VARIANT="$variant"
    mkdir -p "work/$variant"
    bash 01_gen_patterns.sh > "work/$variant/step1.log" 2>&1
    bash 02_cds_extract.sh  > "work/$variant/step2.log" 2>&1
    bash 03_gen_rules.sh    > "work/$variant/step3.log" 2>&1
    echo "[$variant] Done"
  ) &
  pids+=("$!")
done

status=0
for i in "${!pids[@]}"; do
  if ! wait "${pids[i]}"; then
    echo "Calibration failed. See work/${variants[i]}/step*.log" >&2
    status=1
  fi
done
exit "$status"
