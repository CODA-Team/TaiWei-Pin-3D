#!/usr/bin/env bash
# Optional routing experiment using a separate heterogeneous CTS view.
set -euo pipefail
if (( $# != 3 )); then
  echo "Usage: bash $0 DESIGN_NICKNAME CTS_DIRECTORY FRESH_VARIANT" >&2
  exit 2
fi
p=asap7_nangate45_3D
d=$1
v=$3
for part in "$d" "$v"; do
  [[ $part =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || exit 2
done
cts=$(cd "$2" && pwd -P)
root=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(cd "${WORK_HOME:-$root}" && pwd -P)
cd "$root"
export WORK_HOME="$work" DESIGN_CONFIG="$root/designs/$p/$d/config.mk" FLOW_VARIANT="$v" DESIGN_NICKNAME="$d"
test -r "$DESIGN_CONFIG"
export NUM_CORES=${NUM_CORES:-16} OMP_NUM_THREADS=${NUM_CORES:-16}
export ROUTE_BACKEND=f3dgr F3DGR_MODE=joint F3DGR_DRT_MODE=stack
export F3DGR_REPAIR=1 F3DGR_INCREMENTAL=0 SKIP_GRT_REPAIR=0 F3DGR_METAL_SHARING=1
export F3DGR_TOP_GCELL_UM=1.89
out="$WORK_HOME/results/$p/$d/$v"
case "${RDL_ALIGN_M9:-0}" in
  0) mode=() ;;
  1) mode=(--align-m9) ;;
  *) echo "Expected RDL_ALIGN_M9=0 or 1" >&2; exit 2 ;;
esac
mode+=(--bottom-pitch-nm "${RDL_BOTTOM_PITCH_NM:-800}" --top-pitch-nm "${RDL_TOP_PITCH_NM:-800}")
python3 -B scripts_3droute/rdl.py "${mode[@]}" "$cts" "$out"
view="$out/rdl"
export TECH_LEF="$view/lef/$p.lef" F3DGR_PROFILE="$view/f3dgr.json"
export SET_RC_TCL="$view/setRC.tcl" MAKE_TRACKS="$view/make_tracks.tcl"
export RCX_RULES="$view/$p.rcx_patterns.rules"
make_args=(NUM_CORES="$NUM_CORES" ROUTE_BACKEND=f3dgr SKIP_GRT_REPAIR=0 DETAILED_ROUTE_END_ITERATION=20)
make "${make_args[@]}" ord-route
make "${make_args[@]}" ord-final
