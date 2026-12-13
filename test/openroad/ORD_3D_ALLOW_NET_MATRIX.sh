#!/usr/bin/env bash
# Compare tier-local net masks on the same 2D partition for each case.
# Example: MATRIX_CASES=nangate45_3D:gcd REUSE_2DPART_FROM_VARIANT=baseline bash "$0"
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
source test/common/flow_env.sh

read -ra cases <<< "${MATRIX_CASES:-asap7_3D:gcd asap7_nangate45_3D:gcd nangate45_3D:gcd}"
read -ra modes <<< "${MODE_MATRIX:-allownet:on noallownet:off}"
base=${FLOW_VARIANT_BASE:-openroad_cmp}
export REUSE_2DPART_FROM_VARIANT=${REUSE_2DPART_FROM_VARIANT:-openroad}
check_flow_name FLOW_VARIANT_BASE "$base"
[[ "${SKIP_REPORT_METRICS:-0}" != 1 ]] || flow_error "matrix CSV requires final metrics"

metrics=()
for item in "${cases[@]}"; do
  IFS=: read -r platform design extra <<< "$item"
  [[ -n "$design" && -z "$extra" ]] || flow_error "expected platform:design, received $item"
  for mode in "${modes[@]}"; do
    IFS=: read -r label allow obsolete <<< "$mode"
    check_flow_name mode "$label"
    [[ "$allow" == on || "$allow" == off ]] || flow_error "expected label:on or label:off"
    if [[ -n "$obsolete" ]]; then
      echo "[matrix] Ignoring legacy split field in $mode. This flow uses unsplit IO." >&2
    fi
    variant="${base}_${platform}_${design}_${label}"
    PIN3D_ALLOW_NET_FLOW="$allow" bash test/openroad/ORD_3D_NEW_FLOW.sh \
      "$platform" "$variant" openroad "$design"
    metrics+=("reports/$platform/$design/$variant/openroad_eval.json")
  done
done

# Write one row per completed run using the same metric names as CI.
mkdir -p reports/compare_allow_net
csv_path="reports/compare_allow_net/$base.csv"
python3 - "$csv_path" "${metrics[@]}" <<'PYTHON'
import csv
import json
import sys
from pathlib import Path

rows = []
for path in map(Path, sys.argv[2:]):
    data = json.loads(path.read_text())
    row = dict(zip(("platform", "design", "variant"), path.parts[-4:-1]))
    row.update({key: item["value"] for key, item in data.items() if key.startswith("finish__")})
    rows.append(row)
if not rows:
    raise SystemExit("No matrix cases selected")
fields = list(dict.fromkeys(key for row in rows for key in row))
with open(sys.argv[1], "w", newline="") as stream:
    writer = csv.DictWriter(stream, fieldnames=fields)
    writer.writeheader()
    writer.writerows(rows)
PYTHON
echo "[matrix] comparison CSV written to $csv_path"
