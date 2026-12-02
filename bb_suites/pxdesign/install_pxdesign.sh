#!/bin/bash

set -euo pipefail
APP=pxdesign
CLI=pxdesign
PKG="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${PKG}/scripts/install_common.sh"
main "$@"
