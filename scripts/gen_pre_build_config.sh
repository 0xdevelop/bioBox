#!/bin/bash
set -euo pipefail

project_path=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "${project_path}"

if ! command -v go >/dev/null 2>&1; then
  if [[ -x "${HOME}/.local/go/bin/go" ]]; then
    export PATH="${HOME}/.local/go/bin:${PATH}"
  else
    echo "[gen_pre_build_config] go not found in PATH" >&2
    exit 1
  fi
fi

usage() {
  echo "Usage: $0 <linux_amd64|linux_arm64|validate <yaml>|export <yaml>|all|locks>" >&2
  exit 2
}

case "${1:-}" in
  locks)
    [[ $# == 1 ]] || usage
    mkdir -p tmp
    go run scripts/gen_pre_build_config.go -locks
    ;;
  linux_amd64|linux_arm64)
    go run scripts/gen_pre_build_config.go -target "$1"
    ;;
  all)
    go run scripts/gen_pre_build_config.go -target linux_amd64
    go run scripts/gen_pre_build_config.go -target linux_arm64
    ;;
  validate)
    [[ -n "${2:-}" ]] || usage
    go run scripts/gen_pre_build_config.go -validate "$2"
    ;;
  export)
    [[ -n "${2:-}" ]] || usage
    go run scripts/gen_pre_build_config.go -export "$2"
    ;;
  *)
    usage
    ;;
esac
