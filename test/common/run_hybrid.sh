#!/usr/bin/env bash
# Fork one portable placement checkpoint, then run only the requested stages.
# Each step uses the same config and Make target as its native launcher.
set -euo pipefail

if (( $# < 5 )); then
  cat >&2 <<'USAGE'
Usage: bash test/common/run_hybrid.sh <platform> <design> <source_variant> <new_variant> <targets...>
  bash test/common/run_hybrid.sh nangate45_3D gcd cds_place hybrid_cts ord-cts ord-cts-post
  bash test/common/run_hybrid.sh nangate45_3D gcd ord_legal hybrid_opt \
    cds-design-opt ord-cts ord-cts-post
Both DesignOpt targets start from 3_legalize. Keep ord-global-place and ord-legalize together.
Use REUSE_2DPART_FROM_VARIANT with either full launcher for the partition boundary.
USAGE
  exit 1
fi

platform=$1
design=$2
prior=$3
variant=$4
shift 4
cd "$(dirname "$0")/../.."
source test/common/flow_env.sh
check_flow_name platform "$platform"
check_flow_name design "$design"
check_flow_name source_variant "$prior"
check_flow_name variant "$variant"
check_repair_switches
[[ -f "designs/$platform/$design/config.mk" ]] || flow_error "missing 3D design config"

# Validate the whole sequence up front. No implicit placement, legalization,
# repair or clock synthesis is added when the tool changes.
checkpoint=
first=
for target in "$@"; do
  case "$target" in
    ord-global-place)                 input=2_floorplan; output=3_global_place ;;
    ord-legalize)                     input=3_global_place; output=3_legalize ;;
    cds-global-place)                 input=2_floorplan; output=3_legalize ;;
    ord-design-opt|cds-design-opt)    input=3_legalize; output=3_place ;;
    ord-cts)                          input=3_place; output=4_0_cts ;;
    ord-cts-post)                     input=4_0_cts; output=4_cts ;;
    cds-cts)                          input=3_place; output=4_cts ;;
    *) flow_error "unsupported placement/CTS target '$target'" ;;
  esac
  if [[ -z "$first" ]]; then
    first=$input
  elif [[ "$input" != "$checkpoint" ]]; then
    flow_error "$target needs $input, previous target produced $checkpoint"
  fi
  checkpoint=$output
done
[[ "$first" != 3_global_place && "$checkpoint" != 3_global_place ]] ||
  flow_error "run ord-global-place and ord-legalize together before exchanging 3_legalize"

src="results/$platform/$design/$prior/$first"
dst="results/$platform/$design/$variant"
[[ ! -e "$src.incomplete" ]] || flow_error "incomplete source $src"
for ext in def v sdc; do
  [[ -f "$src.$ext" && -s "$src.$ext" ]] || flow_error "missing or empty $src.$ext"
done
# Older Innovus floorplan-only DEF lacks the signal nets needed by read_def.
if [[ "$1" == ord-* ]]; then
  for section in COMPONENTS NETS; do
    grep -Eq "^[[:space:]]*$section[[:space:]]+[1-9][0-9]*[[:space:]]*;" "$src.def" ||
      flow_error "$src.def has no $section. Regenerate this checkpoint with the connected DEF export."
  done
fi
for root in results objects logs reports; do
  path="$root/$platform/$design/$variant"
  [[ ! -e "$path" && ! -L "$path" ]] || flow_error "use a fresh variant, found $path"
done
echo "[hybrid] $src.{def,v,sdc} -> $dst"
mkdir -- "$dst"
cp -L -- "$src".{def,v,sdc} "$dst/"
for target in "$@"; do
  case "$target" in
    ord-*) tool=openroad ;;
    cds-*) tool=cadence ;;
  esac
  bash test/common/run_stage.sh "$platform" "$variant" "$tool" "$design" "$target"
done
echo "[hybrid] completed $dst/$checkpoint"
