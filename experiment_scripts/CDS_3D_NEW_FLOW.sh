#!/usr/bin/env bash
# Backward-compatible entry for a single experiment.
set -euo pipefail
exec bash "$(dirname "${BASH_SOURCE[0]}")/../test/commercial/CDS_3D_NEW_FLOW.sh" "$@"
