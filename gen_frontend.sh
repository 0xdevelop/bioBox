#!/bin/bash
set -e

project_path=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
frontend_path="${project_path}/bb_frontend"
bun_tmp_path="${project_path}/tmp/frontend-bun-tmp"
bun_cache_path="${project_path}/tmp/frontend-bun-cache"

if ! command -v bun >/dev/null 2>&1; then
    echo "bun is required to build frontend"
    exit 1
fi

mkdir -p "${bun_tmp_path}" "${bun_cache_path}"

if ! command -v go >/dev/null 2>&1 && [[ -x "${HOME}/.local/go/bin/go" ]]; then
    export PATH="${HOME}/.local/go/bin:${PATH}"
fi

echo "build frontend"
(
    cd "${frontend_path}"
    TMPDIR="${bun_tmp_path}" \
    BUN_INSTALL_CACHE_DIR="${bun_cache_path}" \
    XDG_CACHE_HOME="${bun_cache_path}" \
    bun install --frozen-lockfile --ignore-scripts
    TMPDIR="${bun_tmp_path}" \
    BUN_INSTALL_CACHE_DIR="${bun_cache_path}" \
    XDG_CACHE_HOME="${bun_cache_path}" \
    bun run build
)
