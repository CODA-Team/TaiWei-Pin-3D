#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 4 ]]; then
  cat >&2 <<'EOF'
Usage: test/openroad/ORD_3D_OPEN_GUI.sh <enablement> <flow_variant> <design_nickname> <stage-or-manifest>

Arguments:
  enablement       Platform / enablement directory under designs/, such as asap7_3D
  flow_variant     Flow variant name under logs/results/objects/reports
  design_nickname  Design nickname under designs/<enablement>/
  stage-or-manifest
                   Either a handoff stage key such as place-init-upper / cts-post,
                   an OpenROAD make target such as ord-place-init-upper / ord-cts-post,
                   or a direct path to a handoff manifest Tcl.

Optional environment variables:
  HANDOFF_VIEW=in|out|auto   Prefer stage input or output artifacts. Default: auto
EOF
  exit 1
fi

ENABLEMENT="$1"
FLOW_VARIANT="$2"
DESIGN_NICKNAME="$3"
STAGE_OR_MANIFEST="$4"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FLOW_ROOT="${SCRIPT_DIR}"
while [[ "${FLOW_ROOT}" != "/" && ! -f "${FLOW_ROOT}/env.sh" ]]; do
  FLOW_ROOT="$(dirname "${FLOW_ROOT}")"
done

if [[ ! -f "${FLOW_ROOT}/env.sh" ]]; then
  echo "ERROR: env.sh not found for ${SCRIPT_DIR}" >&2
  exit 1
fi

cd "${FLOW_ROOT}"

DESIGN_CONFIG_3D="designs/${ENABLEMENT}/${DESIGN_NICKNAME}/config.mk"
DESIGN_CONFIG_2D="designs/${ENABLEMENT}/${DESIGN_NICKNAME}/config2d.mk"

if [[ ! -f "${FLOW_ROOT}/${DESIGN_CONFIG_3D}" ]]; then
  echo "ERROR: missing design config ${DESIGN_CONFIG_3D}" >&2
  exit 1
fi

if [[ ! -f "${FLOW_ROOT}/${DESIGN_CONFIG_2D}" ]]; then
  echo "ERROR: missing design config ${DESIGN_CONFIG_2D}" >&2
  exit 1
fi

stage_to_handoff_and_lef() {
  case "$1" in
    floorplan-3d|ord-3d-floorplan)
      echo "floorplan-3d LEF_FILES"
      ;;
    io-place|ord-3d-io)
      echo "io-place LEF_FILES"
      ;;
    macro-upper|ord-place-macro-upper)
      echo "macro-upper LEF_FILES"
      ;;
    macro-bottom|ord-place-macro-bottom)
      echo "macro-bottom LEF_FILES"
      ;;
    pdn-bottom|ord-3d-pdn-only-bottom)
      echo "pdn-bottom LEF_FILES"
      ;;
    pdn-upper|ord-3d-pdn-only-upper)
      echo "pdn-upper LEF_FILES"
      ;;
    place-init|ord-place-init)
      echo "place-init LEF_FILES"
      ;;
    place-init-upper|ord-place-init-upper)
      echo "place-init-upper LEF_FILES"
      ;;
    place-init-bottom|ord-place-init-bottom)
      echo "place-init-bottom LEF_FILES"
      ;;
    place-upper|ord-place-upper)
      echo "place-upper LEF_FILES"
      ;;
    place-bottom|ord-place-bottom)
      echo "place-bottom LEF_FILES"
      ;;
    gp2lg|ord-gp2lg)
      echo "gp2lg LEF_FILES"
      ;;
    legalize-upper|ord-legalize-upper)
      echo "legalize-upper LEF_FILES"
      ;;
    legalize-bottom|ord-legalize-bottom)
      echo "legalize-bottom LEF_FILES"
      ;;
    global-place|global_place|ord-global-place)
      echo "global-place LEF_FILES"
      ;;
    legalize|ord-legalize)
      echo "legalize LEF_FILES"
      ;;
    design-opt|design_opt|ord-design-opt)
      echo "design-opt LEF_FILES"
      ;;
    placement|ord-placement)
      echo "placement LEF_FILES"
      ;;
    cts|ord-cts)
      echo "cts LEF_FILES"
      ;;
    cts-post|ord-cts-post)
      echo "cts-post LEF_FILES"
      ;;
    route-global|ord-route-global)
      echo "route-global LEF_FILES"
      ;;
    route-detail|ord-route-detail)
      echo "route-detail LEF_FILES"
      ;;
    route|ord-route)
      echo "route LEF_FILES"
      ;;
    final|ord-final)
      echo "final LEF_FILES"
      ;;
    pdn|ord-3d-pdn-only)
      echo "pdn LEF_FILES"
      ;;
    *)
      echo "ERROR: unsupported handoff stage or OpenROAD target '$1'" >&2
      return 1
      ;;
  esac
}

MANIFEST_PATH=""
HANDOFF_STAGE=""
LEF_FILES_VAR=""
GUI_DESIGN_FILE=""
GUI_SDC_FILE=""

if [[ -f "${STAGE_OR_MANIFEST}" ]]; then
  # Existing manifests can still be opened explicitly.
  MANIFEST_PATH="${STAGE_OR_MANIFEST}"
  HANDOFF_STAGE="$(basename "${MANIFEST_PATH}" .tcl)"
  read -r _stage_from_file LEF_FILES_VAR < <(stage_to_handoff_and_lef "${HANDOFF_STAGE}")
else
  read -r HANDOFF_STAGE LEF_FILES_VAR < <(stage_to_handoff_and_lef "${STAGE_OR_MANIFEST}")
  results_dir="results/${ENABLEMENT}/${DESIGN_NICKNAME}/${FLOW_VARIANT}"

  # Refactored stages publish explicit checkpoints, not handoff manifests.
  stage_in=()
  stage_out=()
  shared_sdc=""
  case "${HANDOFF_STAGE}" in
    floorplan-3d)
      stage_out=(2_3_floorplan_3d.def)
      shared_sdc=1_synth.sdc
      ;;
    io-place)
      stage_in=(2_3_floorplan_3d.def)
      stage_out=(2_4_floorplan_io.def)
      shared_sdc=1_synth.sdc
      ;;
    macro-upper)
      stage_in=(2_4_floorplan_io.def)
      stage_out=(2_5_place_macro_upper.def)
      shared_sdc=1_synth.sdc
      ;;
    macro-bottom)
      stage_in=(2_5_place_macro_upper.def)
      stage_out=(2_5_place_macro_bottom.def)
      shared_sdc=1_synth.sdc
      ;;
    pdn-bottom)
      stage_in=(2_5_place_macro_bottom.def)
      stage_out=(2_6_floorplan_pdn_bottom.def)
      shared_sdc=1_synth.sdc
      ;;
    pdn-upper)
      stage_in=(2_6_floorplan_pdn_bottom.def)
      stage_out=(2_floorplan.def)
      shared_sdc=1_synth.sdc
      ;;
    pdn)
      stage_in=(2_5_place_macro_bottom.def)
      stage_out=(2_floorplan.def)
      shared_sdc=1_synth.sdc
      ;;
    gp2lg)
      # Mixed flows use DESIGN_NAME, which may differ from the nickname.
      for path in "$results_dir"/*_3D.tmp.def; do
        [[ -f "$path" ]] && stage_in+=("${path##*/}")
      done
      for path in "$results_dir"/*_3D.lg.def; do
        [[ -f "$path" ]] && stage_out+=("${path##*/}")
      done
      shared_sdc=2_floorplan.sdc
      ;;
    global-place)
      stage_in=(2_floorplan.def)
      stage_out=(3_global_place.odb)
      ;;
    legalize)
      stage_in=(3_global_place.odb)
      stage_out=(3_legalize.odb)
      ;;
    design-opt)
      stage_in=(3_legalize.odb)
      stage_out=(3_place.odb 3_place.def)
      ;;
    placement)
      stage_in=(2_floorplan.def)
      stage_out=(3_place.odb 3_place.def)
      ;;
    cts)
      stage_in=(3_place.def 3_place.odb)
      stage_out=(4_0_cts.odb 4_0_cts.def)
      ;;
    cts-post)
      stage_in=(4_0_cts.def 4_0_cts.odb)
      stage_out=(4_cts.odb 4_cts.def)
      ;;
    route-global)
      stage_in=(4_cts.def)
      stage_out=(5_1_grt.odb)
      ;;
    route-detail)
      stage_in=(5_1_grt.odb)
      stage_out=(5_route.odb 5_route.def)
      ;;
    route)
      stage_in=(4_cts.def)
      stage_out=(5_route.odb 5_route.def)
      ;;
    final)
      stage_in=(5_route.odb 5_route.def)
      stage_out=(6_final.odb 6_final.def)
      ;;
  esac

  if (( ${#stage_out[@]} > 0 )); then
    if [[ "${HANDOFF_VIEW:-auto}" == "in" ]]; then
      candidates=("${stage_in[@]}" "${stage_out[@]}")
    else
      candidates=("${stage_out[@]}" "${stage_in[@]}")
    fi
    for name in "${candidates[@]}"; do
      design_file="${results_dir}/${name}"
      sdc_file="${design_file%.*}.sdc"
      if [[ ! -f "${sdc_file}" && -n "${shared_sdc}" ]]; then
        sdc_file="${results_dir}/${shared_sdc}"
      fi
      if [[ -f "${design_file}" && -f "${sdc_file}" ]]; then
        GUI_DESIGN_FILE="${design_file}"
        GUI_SDC_FILE="${sdc_file}"
        break
      fi
    done
    if [[ -z "${GUI_DESIGN_FILE}" ]]; then
      echo "ERROR: no stage checkpoint with matching SDC in ${results_dir}" >&2
      exit 1
    fi
  else
    MANIFEST_PATH="${results_dir}/handoffs/${HANDOFF_STAGE}.tcl"
  fi
fi

if [[ -z "${GUI_DESIGN_FILE}" && ! -f "${MANIFEST_PATH}" ]]; then
  echo "ERROR: handoff manifest not found: ${MANIFEST_PATH}" >&2
  exit 1
fi

export NUM_CORES="${NUM_CORES:-16}"
source "${FLOW_ROOT}/env.sh"

echo "[gui] enablement=${ENABLEMENT}"
echo "[gui] design=${DESIGN_NICKNAME}"
echo "[gui] flow_variant=${FLOW_VARIANT}"
echo "[gui] handoff_stage=${HANDOFF_STAGE}"
if [[ -n "${GUI_DESIGN_FILE}" ]]; then
  echo "[gui] design_file=${GUI_DESIGN_FILE}"
  echo "[gui] sdc_file=${GUI_SDC_FILE}"
else
  echo "[gui] handoff_tcl=${MANIFEST_PATH}"
fi
echo "[gui] lef_view_var=${LEF_FILES_VAR}"

TMP_MAKEFILE="$(mktemp)"
cleanup() {
  rm -f "${TMP_MAKEFILE}"
}
trap cleanup EXIT

cat > "${TMP_MAKEFILE}" <<'EOF'
.PHONY: __pin3d_open_gui
__pin3d_open_gui:
	@HANDOFF_TCL="$(HANDOFF_TCL)" \
	HANDOFF_VIEW="$(HANDOFF_VIEW)" \
	GUI_STAGE_NAME="$(GUI_STAGE_NAME)" \
	GUI_DESIGN_FILE="$(GUI_DESIGN_FILE)" \
	GUI_SDC_FILE="$(GUI_SDC_FILE)" \
	LEF_FILES="$($(GUI_LEF_FILES_VAR))" \
	$(OPENROAD_EXE) $(OPENROAD_SCRIPTS_DIR)/open_handoff_gui.tcl
EOF

make --no-print-directory \
  -f Makefile -f "${TMP_MAKEFILE}" \
  DESIGN_CONFIG="${DESIGN_CONFIG_3D}" \
  DESIGN_DIMENSION="3D" \
  DESIGN_NICKNAME="${DESIGN_NICKNAME}" \
  FLOW_VARIANT="${FLOW_VARIANT}" \
  USE_FLOW="openroad" \
  HANDOFF_TCL="${MANIFEST_PATH}" \
  HANDOFF_VIEW="${HANDOFF_VIEW:-auto}" \
  GUI_STAGE_NAME="${HANDOFF_STAGE}" \
  GUI_DESIGN_FILE="${GUI_DESIGN_FILE}" \
  GUI_SDC_FILE="${GUI_SDC_FILE}" \
  GUI_LEF_FILES_VAR="${LEF_FILES_VAR}" \
  __pin3d_open_gui
