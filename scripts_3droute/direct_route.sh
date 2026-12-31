#!/usr/bin/env bash
# Run just the experimental, no-RDL mixed interface on a fresh CTS copy.
set -euo pipefail
if (( $# != 3 && $# != 4 )) || [[ ${4:---route} != --route && ${4:-} != --guides-only ]]; then
  echo "Usage: bash $0 DESIGN_NICKNAME CTS_DIRECTORY FRESH_VARIANT [--guides-only]" >&2
  exit 2
fi
for part in "$1" "$3"; do
  [[ $part =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || exit 2
done
root=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(cd "${WORK_HOME:-$root}" && pwd -P)
cts=$(cd "$2" && pwd -P)
cd "$root"
p=asap7_nangate45_3D
export WORK_HOME="$work" DESIGN_CONFIG="$root/designs/$p/$1/config.mk" FLOW_VARIANT="$3" DESIGN_NICKNAME="$1"
test -r "$DESIGN_CONFIG"
test ! -e "$cts/4_cts.incomplete"
for ext in def sdc v; do test -s "$cts/4_cts.$ext"; done
out="$work/results/$p/$1/$3"
mkdir -p "$(dirname "$out")"
mkdir "$out"
cp "$cts"/4_cts.{def,v,sdc} "$out/"
view="$out/direct"
python3 -B scripts_3droute/direct_hbt.py "$view"
export TECH_LEF="$view/lef/$p.lef" F3DGR_PROFILE="$view/f3dgr.json"
export NUM_CORES=${NUM_CORES:-16} OMP_NUM_THREADS=${NUM_CORES:-16}
export ROUTE_BACKEND=f3dgr F3DGR_MODE=joint F3DGR_DRT_MODE=stack
export F3DGR_REPAIR=1 F3DGR_INCREMENTAL=0 SKIP_GRT_REPAIR=0 F3DGR_METAL_SHARING=1 F3DGR_TOP_GCELL_UM=1.89
args=(NUM_CORES="$NUM_CORES" ROUTE_BACKEND=f3dgr SKIP_GRT_REPAIR=0 DETAILED_ROUTE_END_ITERATION=20)
if [[ ${4:-} == --guides-only ]]; then
  make "${args[@]}" ord-f3dgr-guides
else
  make "${args[@]}" ord-route
  make "${args[@]}" ord-final
fi
