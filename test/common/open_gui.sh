#!/usr/bin/env bash
# Inspect one saved stage. The Make target identifies the tool and checkpoint.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: bash test/common/open_gui.sh <platform> <variant> <design> <target> [--input] [--check]

  ord-*    OpenROAD                 cds-*    Innovus
  --input  Inspect the stage input instead of its output.
  --check  Print the selected files without starting an EDA tool or using DISPLAY.

Examples:
  bash test/common/open_gui.sh nangate45_3D demo swerv_wrapper ord-route-global
  bash test/common/open_gui.sh nangate45_3D demo swerv_wrapper cds-design-opt --input --check
EOF
}

if [[ ${1:-} == --help ]]; then usage; exit 0; fi
if (( $# < 4 )); then usage >&2; exit 2; fi
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
source test/common/flow_env.sh
target=$4
case "$target" in
  ord-*) tool=openroad ;;
  cds-*) tool=cadence ;;
  *) flow_error "expected an ord-* or cds-* Make target, got '$target'" ;;
esac
init_flow "$1" "$2" "$tool" "$3"
shift 4
side=out
check_only=0
for option in "$@"; do
  case "$option" in
    --input) side=in ;;
    --check) check_only=1 ;;
    *) flow_error "unknown option '$option' (see --help)" ;;
  esac
done

# The 2D stages use their own technology but share the 3D variant directory.
config=$DESIGN_CONFIG_3D
case "$target" in
  ord-floorplan|ord-io|ord-2d-opt|cds-floorplan|cds-io|cds-2d-opt)
    config=$DESIGN_CONFIG_2D
    export DESIGN_DIMENSION=2D ;;
esac
[[ -f $config ]] || flow_error "missing $config"

# Resolve the exact files before opening a display or checking out a license.
# Each line is one value, including empty fields. Never evaluate a shell fragment.
selection=$(tclsh test/common/gui_checkpoint.tcl "$target" "$side" "$RESULTS_DIR")
{
  IFS= read -r GUI_DESIGN_FILE
  IFS= read -r GUI_SDC_FILE
  IFS= read -r GUI_VERILOG_FILE
  IFS= read -r GUI_LEF_VIEW
} <<< "$selection"
export GUI_DESIGN_FILE GUI_SDC_FILE GUI_VERILOG_FILE GUI_LEF_VIEW
echo "[gui] $target $side ($tool)  config=$config  LEF=$GUI_LEF_VIEW"
echo "[gui] design=$GUI_DESIGN_FILE"
echo "[gui] sdc=$GUI_SDC_FILE"
if [[ -n $GUI_VERILOG_FILE ]]; then echo "[gui] verilog=$GUI_VERILOG_FILE"; fi
if (( check_only )); then exit 0; fi

[[ -n ${DISPLAY:-} ]] || flow_error "DISPLAY is unset. Use a graphical session or --check."
if command -v xdpyinfo >/dev/null; then
  xdpyinfo >/dev/null 2>&1 || flow_error "cannot access DISPLAY=$DISPLAY"
fi
if [[ -n ${SLURM_CPUS_PER_TASK:-} ]]; then export NUM_CORES="$SLURM_CPUS_PER_TASK"; fi
if [[ $tool == cadence ]]; then
  mkdir -p "$LOG_DIR"
  export GUI_LOG="$LOG_DIR/gui.$target.$side.$$.log"
fi

# This Make recipe only resolves platform libraries and launches the viewer.
make --no-print-directory -f Makefile -f test/common/gui.mk \
  "DESIGN_CONFIG=$config" "DESIGN_DIMENSION=$DESIGN_DIMENSION" "USE_FLOW=$tool" open-gui
