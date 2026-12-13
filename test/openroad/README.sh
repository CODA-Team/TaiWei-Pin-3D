#!/usr/bin/env bash
# Minimal full run. Set START_FROM=ord-global-place to reuse the floorplan.
set -euo pipefail
exec bash "$(dirname "${BASH_SOURCE[0]}")/ORD_3D_NEW_FLOW.sh" \
  nangate45_3D "${FLOW_VARIANT:-example}" openroad gcd
