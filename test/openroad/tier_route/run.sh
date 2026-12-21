#!/usr/bin/env bash
set -eu

fixture_dir=$(cd "$(dirname "$0")" && pwd)
repo_dir=$(cd "$fixture_dir/../../.." && pwd)
export SCRIPTS="${SCRIPTS:-$repo_dir/scripts_openroad}"
export PLATFORMS="${PLATFORMS:-$repo_dir/platforms}"
export TEST_TMPDIR
TEST_TMPDIR=$(mktemp -d)
trap 'rm -rf -- "$TEST_TMPDIR"' EXIT
cd "$TEST_TMPDIR"
openroad_bin=${OPENROAD:-openroad}
for check in halo pg tier port_tree gr mage; do
    "$openroad_bin" -no_init -exit "$fixture_dir/check_${check}.tcl"
done
for platform in asap7_3D nangate45_3D; do
    PLATFORM="$platform" "$openroad_bin" -no_init -exit "$fixture_dir/check_sram.tcl"
done
python3 "$fixture_dir/check_reports.py"

python3 "$fixture_dir/check_mage_auto.py"
