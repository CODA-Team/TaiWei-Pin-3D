#!/usr/bin/env bash
# Source with a variant name, or set FLOW_VARIANT before running a step.
export PROJ_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export FLOW_VARIANT="${1:-${FLOW_VARIANT:-}}"

# The platform name selects the same LEF used for implementation.
unset RCX_PATTERN_S_LIST
case "$FLOW_VARIANT" in
  asap7_3D|asap7_nangate45_3D|nangate45_3D)
    export TECH_LEF="$PROJ_ROOT/../$FLOW_VARIANT/lef/$FLOW_VARIANT.lef"
    if [[ "$FLOW_VARIANT" == asap7_3D ]]; then
      # The last sample spans the 0.968 um gap between 0.032 um RDL wires.
      export RCX_PATTERN_S_LIST="1 2 2.5 3 3.5 4 4.5 5 6 8 10 12 30.25"
    fi
    ;;
  *)
    # Keep local calibration experiments separate from the platform inputs.
    if [[ ! "$FLOW_VARIANT" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]]; then
      echo "Expected a technology variant name" >&2
      return 1
    fi
    export TECH_LEF="$PROJ_ROOT/input/$FLOW_VARIANT.lef"
    ;;
esac
if [[ ! -f "$TECH_LEF" ]]; then
  echo "Missing technology LEF for $FLOW_VARIANT: $TECH_LEF" >&2
  return 1
fi

export OPENROAD_BIN="${OPENROAD_BIN:-$PROJ_ROOT/../../../ORFS-Research/tools/install/OpenROAD/bin/openroad}"
export CDS_BIN="${CDS_BIN:-$(command -v innovus || true)}"
export NUM_CORES="${NUM_CORES:-${SLURM_CPUS_PER_TASK:-16}}"
export CDS_RC_SETUP_TCL="${CDS_RC_SETUP_TCL:-}"

export TCL_GEN_PATTERNS="$PROJ_ROOT/script/01_gen_patterns.tcl"
export TCL_CDS_EXTRACT="$PROJ_ROOT/script/02_cds_extract.tcl"
export TCL_GEN_RULES="$PROJ_ROOT/script/03_ord_gen_rules.tcl"

export WORK_DIR="$PROJ_ROOT/work/$FLOW_VARIANT"
export CDS_OUT_DIR="$WORK_DIR/cds"
export ORD_OUT_DIR="$WORK_DIR/ord"
export LOG_DIR="$WORK_DIR/log"
export PATTERN_DEF="$WORK_DIR/patterns.def"
export PATTERN_V="$WORK_DIR/patterns.v"
export PATTERN_SPEF="$CDS_OUT_DIR/patterns.spef"
export RCX_RULES="$PROJ_ROOT/output/$FLOW_VARIANT.rcx_patterns.rules"

mkdir -p "$CDS_OUT_DIR" "$ORD_OUT_DIR" "$LOG_DIR" "$PROJ_ROOT/output"
echo "[ENV] $FLOW_VARIANT uses $TECH_LEF" >&2
