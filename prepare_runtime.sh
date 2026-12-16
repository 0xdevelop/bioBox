#!/bin/bash
set -euo pipefail

bb_runtime_usage() {
  echo 'Usage: ./prepare_runtime.sh protenix|pxdesign|all'
  echo 'Prepare development environments only. No build, service install or resource downloads.'
}

[[ $# == 1 ]] || { bb_runtime_usage >&2; exit 2; }
case "$1" in
  -h|--help) bb_runtime_usage; exit 0 ;;
  protenix|pxdesign) suites=("$1") ;;
  all) suites=(protenix pxdesign) ;;
  *) bb_runtime_usage >&2; exit 2 ;;
esac

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for suite in "${suites[@]}"; do
  SKIP_WEIGHTS=1 bash "$root/scripts/suites/$suite/prepare_runtime_$suite.sh"
done
