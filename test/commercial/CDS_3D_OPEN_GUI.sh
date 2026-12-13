#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 4 ]]; then
  cat >&2 <<'EOF'
Usage: test/commercial/CDS_3D_OPEN_GUI.sh <enablement> <flow_variant> <design_nickname> <stage-or-manifest>

Arguments:
  enablement       Platform / enablement directory under designs/, such as asap7_3D
  flow_variant     Flow variant name under logs/results/objects/reports
  design_nickname  Design nickname under designs/<enablement>/
  stage-or-manifest
                   Either a handoff stage key such as place-init / final-restore,
                   a Cadence make target such as cds-place-init / cds-restore,
                   or a direct path to a handoff manifest Tcl.

Optional environment variables:
  HANDOFF_VIEW=in|out|auto   Prefer manifest input or output artifacts. Default: auto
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
if [[ ! -f "${FLOW_ROOT}/${DESIGN_CONFIG_3D}" ]]; then
  echo "ERROR: missing design config ${DESIGN_CONFIG_3D}" >&2
  exit 1
fi

stage_to_handoff_and_lef() {
  case "$1" in
    floorplan-2d|cds-floorplan)
      echo "floorplan-2d LEF_FILES"
      ;;
    io-2d|cds-io)
      echo "io-2d LEF_FILES"
      ;;
    preplace|cds-preplace|cds-2d-opt)
      echo "preplace LEF_FILES"
      ;;
    floorplan-3d|cds-3d-floorplan)
      echo "floorplan-3d LEF_FILES"
      ;;
    io-place|cds-3d-io)
      echo "io-place LEF_FILES"
      ;;
    macro-upper|cds-place-macro-upper)
      echo "macro-upper LEF_FILES_BOTTOM_COVER"
      ;;
    macro-bottom|cds-place-macro-bottom)
      echo "macro-bottom LEF_FILES_UPPER_COVER"
      ;;
    pdn|cds-3d-pdn-only)
      echo "pdn LEF_FILES"
      ;;
    place-init|cds-place-init)
      echo "place-init LEF_FILES"
      ;;
    global-place|cds-global-place|cds-global-place-rounds)
      echo "global-place LEF_FILES"
      ;;
    design-opt|cds-design-opt)
      echo "design-opt LEF_FILES"
      ;;
    cts-owner-tree|cds-cts-owner-tree)
      echo "cts-owner-tree LEF_FILES_CTS_OWNER"
      ;;
    cts-receive-opt|cds-cts-receive-opt)
      echo "cts-receive-opt LEF_FILES_CTS_RECEIVE"
      ;;
    cts-finalize|cds-cts-finalize)
      echo "cts-finalize LEF_FILES_CTS_FINALIZE"
      ;;
    route-only|cds-route-only)
      echo "route-only LEF_FILES_ROUTE_ONLY"
      ;;
    postroute-receive|cds-postroute-receive)
      echo "postroute-receive LEF_FILES_POSTROUTE_RECEIVE"
      ;;
    postroute-finalize|cds-postroute-finalize)
      echo "postroute-finalize LEF_FILES_ROUTE"
      ;;
    postroute-owner|cds-postroute-owner)
      echo "postroute-owner LEF_FILES_POSTROUTE_OWNER"
      ;;
    route-legacy|cds-route)
      echo "route-legacy LEF_FILES_ROUTE"
      ;;
    final|cds-final)
      echo "final LEF_FILES_ROUTE"
      ;;
    final-restore|cds-restore)
      echo "final-restore LEF_FILES_ROUTE"
      ;;
    cds-3d-flow-2dpart|cds-pre|cds-cts|cds-cts-logs|cds-tiered-postroute-eco)
      echo "ERROR: aggregate/non-GUI Cadence target '$1' is not directly openable; use a concrete handoff stage" >&2
      return 1
      ;;
    *)
      echo "ERROR: unsupported handoff stage or Cadence target '$1'" >&2
      return 1
      ;;
  esac
}

MANIFEST_PATH=""
HANDOFF_STAGE=""
LEF_FILES_VAR=""

if [[ -f "${STAGE_OR_MANIFEST}" ]]; then
  MANIFEST_PATH="${STAGE_OR_MANIFEST}"
  HANDOFF_STAGE="$(basename "${MANIFEST_PATH}" .tcl)"
  read -r _stage_from_file LEF_FILES_VAR < <(stage_to_handoff_and_lef "${HANDOFF_STAGE}")
else
  read -r HANDOFF_STAGE LEF_FILES_VAR < <(stage_to_handoff_and_lef "${STAGE_OR_MANIFEST}")
  MANIFEST_PATH="results/${ENABLEMENT}/${DESIGN_NICKNAME}/${FLOW_VARIANT}/handoffs/${HANDOFF_STAGE}.tcl"
fi

if [[ ! -f "${MANIFEST_PATH}" ]]; then
  echo "ERROR: handoff manifest not found: ${MANIFEST_PATH}" >&2
  exit 1
fi

source "${FLOW_ROOT}/env.sh"

case "$HANDOFF_STAGE" in
  floorplan-2d|io-2d|preplace)
    gui_config="designs/${ENABLEMENT}/${DESIGN_NICKNAME}/config2d.mk"
    gui_dimension=2D ;;
  *) gui_config="$DESIGN_CONFIG_3D"; gui_dimension=3D ;;
esac

GUI_LOG="logs/${ENABLEMENT}/${DESIGN_NICKNAME}/${FLOW_VARIANT}/cadence_open_gui.${HANDOFF_STAGE}.log"
mkdir -p "$(dirname "${GUI_LOG}")"

echo "[gui] enablement=${ENABLEMENT}"
echo "[gui] design=${DESIGN_NICKNAME}"
echo "[gui] flow_variant=${FLOW_VARIANT}"
echo "[gui] handoff_stage=${HANDOFF_STAGE}"
echo "[gui] handoff_tcl=${MANIFEST_PATH}"
echo "[gui] lef_view_var=${LEF_FILES_VAR}"
echo "[gui] gui_log=${GUI_LOG}"

TMP_MAKEFILE="$(mktemp)"
cleanup() {
  rm -f "${TMP_MAKEFILE}"
}
trap cleanup EXIT

cat > "${TMP_MAKEFILE}" <<'EOF'
.PHONY: __pin3d_cds_open_gui
__pin3d_cds_open_gui:
	@HANDOFF_TCL="$(HANDOFF_TCL)" \
	HANDOFF_VIEW="$(HANDOFF_VIEW)" \
	LEF_FILES="$($(GUI_LEF_FILES_VAR))" \
	$(INNOVUS_EXE) -overwrite -log "$(GUI_LOG)" -files $(CADENCE_SCRIPTS_DIR)/open_handoff_gui.tcl
EOF

make --no-print-directory \
  -f Makefile -f "${TMP_MAKEFILE}" \
  DESIGN_CONFIG="$gui_config" \
  DESIGN_DIMENSION="$gui_dimension" \
  DESIGN_NICKNAME="${DESIGN_NICKNAME}" \
  FLOW_VARIANT="${FLOW_VARIANT}" \
  USE_FLOW="cadence" \
  HANDOFF_TCL="${MANIFEST_PATH}" \
  HANDOFF_VIEW="${HANDOFF_VIEW:-auto}" \
  GUI_LEF_FILES_VAR="${LEF_FILES_VAR}" \
  GUI_LOG="${GUI_LOG}" \
  __pin3d_cds_open_gui
