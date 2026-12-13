#!/usr/bin/env bash
# Run Swerv Wrapper from RTL through extracted timing in one fresh variant.
# Load Cadence and OpenROAD before running. Set NUM_CORES for a local run.
set -euo pipefail
if (( $# != 1 )); then
  echo "Usage: bash experiment_scripts/HYBRID_SWERV.sh <new_variant>" >&2
  exit 2
fi

# Slurm executes a spooled copy of the script. Submit from the repository root.
cd "${SLURM_SUBMIT_DIR:-$(dirname "${BASH_SOURCE[0]}")/..}"
source test/common/flow_env.sh
platform=nangate45_3D
design=swerv_wrapper
variant=$1
check_flow_name variant "$variant"
check_repair_switches
if [[ -n ${SLURM_CPUS_PER_TASK:-} ]]; then
  export NUM_CORES="$SLURM_CPUS_PER_TASK"
fi

# Refuse prior results and reserve the log directory before starting any tool.
run_dir="$platform/$design/$variant"
for root in logs objects reports results; do
  path="$root/$run_dir"
  [[ ! -e "$path" && ! -L "$path" ]] || flow_error "use a fresh variant, found $path"
done
mkdir -p "logs/$platform/$design"
mkdir "logs/$run_dir"

stage() {
  local target=$1 tool
  case "$target" in
    cds-*) tool=cadence ;;
    ord-*) tool=openroad ;;
    *) flow_error "unknown stage $target" ;;
  esac
  echo "$(date -Is) start $target"
  bash test/common/run_stage.sh "$platform" "$variant" "$tool" "$design" "$target"
  echo "$(date -Is) done $target"
}

# Record the resolved 2D and 3D options for both engines.
stage cds-show-config
stage ord-show-config

# Genus synthesis, Innovus physical synthesis, then TritonPart and 3D mapping.
stage cds-synth
stage cds-floorplan
stage cds-io
stage cds-2d-opt
stage cds-tier-partition

# OpenROAD publishes a connected, legal 3_legalize.{def,v,sdc}.
stage ord-3d-floorplan
stage ord-3d-io
stage ord-place-macro-upper
stage ord-place-macro-bottom
stage ord-3d-pdn-only
stage ord-global-place
stage ord-legalize

# Innovus optimizes and refines each tier before publishing 3_place.
stage cds-design-opt

# Keep the clock tree, both routing stages and RC extraction in OpenROAD.
stage ord-cts
stage ord-cts-post
stage ord-route-global
stage ord-route-detail
stage ord-final
echo "Final metrics: reports/$run_dir/openroad_eval.json"
