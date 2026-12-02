#!/bin/bash

set -euo pipefail
APP=protenix
CLI=protenix
PKG="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${PKG}/scripts/install_common.sh"
main "$@"
