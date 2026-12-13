#!/usr/bin/env bash
# Run the standalone 2D reference from the matching cds-io checkpoint.
# Usage: bash experiment_scripts/CDS_2D_FLOW.sh [platform design [variant]]
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../test/common/flow_env.sh"

run_reference() (
  init_flow "$1" "$3" cadence "$2"
  export DESIGN_DIMENSION=2D
  run_make cds-2d_flow
)

if (( $# == 0 )); then
  for platform in nangate45_3D asap7_3D; do
    for design in aes ibex jpeg; do
      run_reference "$platform" "$design" "${FLOW_VARIANT:-cadence}"
    done
  done
elif (( $# == 2 || $# == 3 )); then
  run_reference "$1" "$2" "${3:-${FLOW_VARIANT:-cadence}}"
else
  flow_error "usage: $0 [platform design [variant]]"
fi
