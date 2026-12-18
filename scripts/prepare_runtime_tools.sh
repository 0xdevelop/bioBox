#!/bin/bash

set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check_host_env.sh"

bb_runtime_install_uv_python() {
  if [[ "$(id -u)" -eq 0 && ( -z "${SUDO_USER:-}" || "${SUDO_USER}" == "root" ) ]]; then
    log "refusing to install uv as root (uid=0) without SUDO_USER"
    return 1
  fi
  as_install_user mkdir -p "${UV_INSTALL_DIR}" "${UV_PYTHON_INSTALL_DIR}" "${UV_CACHE_DIR}" || return 1
  if [[ -z "${UV_BIN}" || ! -x "${UV_BIN}" ]]; then
    log "installing user tools"
    as_install_user env UV_INSTALL_DIR="${UV_INSTALL_DIR}" UV_NO_MODIFY_PATH=1 \
      bash -o pipefail -c 'curl -LsSf https://astral.sh/uv/install.sh | sh' || return 1
    if [[ -x "${UV_INSTALL_DIR}/bin/uv" ]]; then
      UV_BIN="${UV_INSTALL_DIR}/bin/uv"
    elif [[ -x "${UV_INSTALL_DIR}/uv" ]]; then
      UV_BIN="${UV_INSTALL_DIR}/uv"
    else
      log "uv executable missing after setup"
      return 1
    fi
  fi
  log "installing Python 3.14"
  as_install_user env UV_PYTHON_INSTALL_DIR="${UV_PYTHON_INSTALL_DIR}" UV_CACHE_DIR="${UV_CACHE_DIR}" \
    "${UV_BIN}" python install 3.14 || return 1
  if ! uv_has_python_314 "${UV_BIN}"; then
    log "uv is installed but still cannot resolve Python 3.14"
    return 1
  fi
  log "Python 3.14 ready"
}

# 检测系统条件通过后才允许写入用户工具目录，调用方复用选中的 uv。
bb_runtime_prepare_tools() {
  local PREFIX INSTALL_USER
  local HOST_ENV_PREFIX="$1"
  bb_host_init || return 1
  bb_host_check_system || return 1
  if ! check_uv; then
    bb_runtime_install_uv_python || return 1
    check_uv || return 1
  fi
  export UV_PYTHON_INSTALL_DIR UV_CACHE_DIR
}

# prepare 会先查状态。只接收 stdout 的状态，确认提示和错误直接显示在终端。
bb_runtime_prepare_resources() {
  local native="$1" set_id="$2" root="$3" env_file="$4"
  local args=(resource) result rc=0 state="" pattern='"state":"([^"]+)"'
  if [[ ! -x "$native" ]]; then
    echo "缺少 bioBox 资源管理程序，无法检查 $set_id。" >&2
    return 1
  fi
  if [[ -n "$root" ]]; then args+=(--root "$root"); fi
  if [[ -n "$env_file" && -f "$env_file" ]]; then args+=(--env-file "$env_file"); fi
  result=$("$native" "${args[@]}" prepare "$set_id") || rc=$?
  if [[ "$result" =~ $pattern ]]; then state="${BASH_REMATCH[1]}"; fi
  case "$rc:$state" in
    0:ready) return 0 ;;
    3:download_disabled|3:awaiting_confirmation|1:misconfigured) return 10 ;;
  esac
  echo "资源检查失败，集合 $set_id，状态 ${state:-unknown}，退出码 $rc。" >&2
  return 1
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  [[ $# == 1 && "$1" == prepare ]] || { echo 'Expected explicit prepare action' >&2; exit 2; }
  bb_runtime_prepare_tools "${HOST_ENV_PREFIX:-}"
fi
