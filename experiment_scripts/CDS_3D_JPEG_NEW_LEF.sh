#!/usr/bin/env bash
set -euo pipefail
exec bash "$(dirname "${BASH_SOURCE[0]}")/CDS_3D_BATCH.sh" "${FLOW_VARIANT:-NEW_LEF}" jpeg swerv_wrapper
