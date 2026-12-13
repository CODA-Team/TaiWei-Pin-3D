#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 5 ]]; then
  cat >&2 <<'EOF'
Usage: test/common/run_stage.sh <enablement> <flow_variant> <use_flow> <design_nickname> <make_target>

Arguments:
  enablement      Platform / enablement directory under designs/.
  flow_variant    Flow variant name used for logs/results/objects/reports.
  use_flow        Flow selector: openroad or cadence.
  design_nickname Design nickname under designs/<enablement>/.
  make_target     Single make target to run, such as ord-pre or cds-final.

Notes:
  - ord-show-config and cds-show-config print both configurations without running design tools.
  - Other requests run one Make target with the corresponding config.
  - OpenROAD synthesis through tier partition, ord-2d_flow, ord-coarse-partition
    and ord-3dsyn-handoff use config2d.mk.
  - cds-synth, cds-floorplan, cds-io, cds-2d-opt, cds-2d_flow, cds-preplace, cds-tier-partition and cds-3d-flow-2dpart use config2d.mk.
  - Both halves share the selected 3D experiment directory.
  - ord-tier-partition and cds-tier-partition solve PAR_BAL_ITERATION points
    (default 11) once each with PAR_SEED (default 1). PAR_JOBS OpenROAD
    processes (default 2) share the point queue and NUM_CORES.
  - ord-test-partition uses the same 2D ODB. Set PAR_LOG_ONLY=1 to keep the
    existing partition. Set PAR_SEED to run a single seed at each point.
  - Set SKIP_<stage>_REPAIR=1 or skip just one operation, e.g. SKIP_GRT_REPAIR_HOLD=1.
    See DOC/openroad_3d_cooptimization_strategy.md for stage defaults.
EOF
  exit 1
fi

source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
init_flow "$1" "$2" "$3" "$4"
[[ "$5" =~ ^(ord-|cds-)[[:alnum:]_-]+$ || "$5" == clean_all || "$5" == prep-libs ]] || flow_error "invalid Make target '$5'"
run_make "$5"
