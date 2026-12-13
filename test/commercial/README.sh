#!/usr/bin/env bash
set -euo pipefail

# Run the example through the same stage sequence as the commercial launcher.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec bash "$SCRIPT_DIR/CDS_3D_NEW_FLOW.sh" nangate45_3D "${FLOW_VARIANT:-example}" cadence gcd
