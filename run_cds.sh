#!/usr/bin/env bash
# Pass host names as separate arguments, e.g. --host-list node1 node2 --case ibex.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
if (( $# == 0 )); then set -- --help; fi
exec python3 run_experiments.py --flow cds "$@"
