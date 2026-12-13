#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FLOW_ROOT="${SCRIPT_DIR}"
while [[ "${FLOW_ROOT}" != "/" && ! -f "${FLOW_ROOT}/env.sh" ]]; do
  FLOW_ROOT="$(dirname "${FLOW_ROOT}")"
done

if [[ ! -f "${FLOW_ROOT}/env.sh" ]]; then
  echo "ERROR: env.sh not found for ${SCRIPT_DIR}" >&2
  exit 1
fi

default_cases="asap7_3D:ibex asap7_nangate45_3D:ibex nangate45_3D:ibex"
default_cases+=" asap7_3D:swerv_wrapper asap7_nangate45_3D:swerv_wrapper nangate45_3D:swerv_wrapper"
MATRIX_CASES="${MATRIX_CASES:-$default_cases}"
# Compare only the optimization masks. Both variants feed IO directly to upper macro placement.
MODE_MATRIX="${MODE_MATRIX:-allownet:on noallownet:off}"
FLOW_VARIANT_BASE="${FLOW_VARIANT_BASE:-cadence_cmp}"
OUTER_ITERATIONS="${OUTER_ITERATIONS:-1}"
REUSE_2DPART_FROM_VARIANT="${REUSE_2DPART_FROM_VARIANT:-}"

CSV_DIR="${FLOW_ROOT}/reports/compare_allow_net"
CSV_PATH="${CSV_DIR}/${FLOW_VARIANT_BASE}.csv"
# Validate every selection before replacing the previous CSV or running a case.
for entry in ${MODE_MATRIX}; do
  if [[ ! "$entry" =~ ^[[:alnum:]_.-]+:(on|off)$ ]]; then
    echo "Expected label:on or label:off, got $entry" >&2
    exit 1
  fi
done
mkdir -p "${CSV_DIR}"

cat > "${CSV_PATH}" <<'EOF'
enablement,design,mode_label,allow_net_flow,flow_variant,final_hb_via_phys,final_cross_tier_all,final_cross_upper_bottom,final_cross_upper_io,final_cross_bottom_io,final_cross_upper_bottom_io,final_cross_unknown,core_area,wns,tns,drc_violations,fep_violations,total_power,wire_length,final_summary_path
EOF

append_csv_row() {
  python3 - "$@" <<'PY'
import csv
import pathlib
import sys

(
    enablement,
    design,
    mode_label,
    allow_flow,
    flow_variant,
    final_summary,
) = sys.argv[1:]


def parse_final_summary(path_str):
    labels = {
        "HB VIA Count (Phys)": "final_hb_via_phys",
        "Cross-Tier Nets": "final_cross_tier_all",
        "Upper_Bottom": "final_cross_upper_bottom",
        "Upper_IO": "final_cross_upper_io",
        "Bottom_IO": "final_cross_bottom_io",
        "Upper_Bottom_IO": "final_cross_upper_bottom_io",
        "Unknown_Tier": "final_cross_unknown",
        "Core Area": "core_area",
        "WNS (ns)": "wns",
        "TNS (ns)": "tns",
        "DRC Violations": "drc_violations",
        "FEP Violations": "fep_violations",
        "Total Power": "total_power",
        "Wire Length": "wire_length",
    }
    data = {value: "" for value in labels.values()}
    path = pathlib.Path(path_str)
    for line in path.read_text().splitlines():
        # Match the whole label so Upper_Bottom_IO cannot replace Upper_Bottom.
        fields = line.rsplit(None, 1)
        if len(fields) == 2 and fields[0] in labels:
            data[labels[fields[0]]] = fields[1]
    return data


final_data = parse_final_summary(final_summary)

row = [
    enablement,
    design,
    mode_label,
    allow_flow,
    flow_variant,
    final_data["final_hb_via_phys"],
    final_data["final_cross_tier_all"],
    final_data["final_cross_upper_bottom"],
    final_data["final_cross_upper_io"],
    final_data["final_cross_bottom_io"],
    final_data["final_cross_upper_bottom_io"],
    final_data["final_cross_unknown"],
    final_data["core_area"],
    final_data["wns"],
    final_data["tns"],
    final_data["drc_violations"],
    final_data["fep_violations"],
    final_data["total_power"],
    final_data["wire_length"],
    final_summary,
]

writer = csv.writer(sys.stdout)
writer.writerow(row)
PY
}

for case_entry in ${MATRIX_CASES}; do
  enablement="${case_entry%%:*}"
  design="${case_entry##*:}"

  for mode_entry in ${MODE_MATRIX}; do
    IFS=":" read -r mode_label allow_flow <<< "${mode_entry}"
    flow_variant="${FLOW_VARIANT_BASE}_${mode_label}"

    echo "[matrix] enablement=${enablement} design=${design} mode=${mode_label} allow=${allow_flow}"
    PIN3D_ALLOW_NET_FLOW="${allow_flow}" \
    OUTER_ITERATIONS="${OUTER_ITERATIONS}" \
    REUSE_2DPART_FROM_VARIANT="${REUSE_2DPART_FROM_VARIANT}" \
    SKIP_2D_PART="${SKIP_2D_PART:-0}" \
      bash "${SCRIPT_DIR}/CDS_3D_NEW_FLOW.sh" "${enablement}" "${flow_variant}" cadence "${design}"

    log_dir="${FLOW_ROOT}/logs/${enablement}/${design}/${flow_variant}"
    final_summary="${log_dir}/innovus_final_summary.txt"
    append_csv_row "$enablement" "$design" "$mode_label" "$allow_flow" \
      "$flow_variant" "$final_summary" >> "$CSV_PATH"
  done
done

echo "[matrix] comparison CSV written to ${CSV_PATH}"
