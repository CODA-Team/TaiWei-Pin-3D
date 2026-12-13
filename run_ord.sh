#!/usr/bin/env bash
# Batch runner. For one design, use test/openroad/ORD_3D_NEW_FLOW.sh.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
# Without a selection, preview the jobs instead of launching every case.
if [[ $# -eq 0 ]]; then set -- --list; fi
exec python3 run_experiments.py --flow ord "$@"
