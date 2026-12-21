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
bb_runtime_resource_command() {
  local native="$1" root="$2" env_file="$3" action="$4" set_id="$5"
  printf '%q resource' "$native"
  [[ -n "$root" ]] && printf ' --root %q' "$root"
  if [[ -n "$env_file" && -f "$env_file" ]]; then
    printf ' --env-file %q' "$env_file"
  fi
  printf ' %q %q' "$action" "$set_id"
}

bb_runtime_resource_config_path() {
  case "$1" in
    protenix.*) printf '%s' 'cli_cfg.protenix.resources.download.download_enabled' ;;
    pxdesign.*) printf '%s' 'cli_cfg.pxdesign.resources.download.download_enabled' ;;
    *) printf '%s' '对应套件的 resources.download.download_enabled' ;;
  esac
}

bb_runtime_resource_guidance() {
  local native="$1" set_id="$2" root="$3" env_file="$4" state="$5"
  echo "资源准备未开始，集合 ${set_id} 当前状态为 ${state}。" >&2
  printf '  查看缺项：%s\n' "$(bb_runtime_resource_command "$native" "$root" "$env_file" status "$set_id")" >&2
  case "$state" in
    download_disabled)
      echo "  请先确认清单中的来源和 SHA256，再在配置键 $(bb_runtime_resource_config_path "$set_id") 中显式开启 download_enabled。" >&2
      ;;
    source_missing)
      echo "  标记为 [缺少有效来源] 的文件不能开始下载。请先补齐可信 URL 与 SHA256，或提供已通过校验的本地文件，再重新查看 status。" >&2
      ;;
    awaiting_confirmation)
      echo "  当前清单可以准备，但还没有下载确认。请在终端执行以下 prepare 命令并按提示确认。" >&2
      ;;
    misconfigured)
      echo "  资源配置不可用。请先修正 runtime env、清单或路径占位符，再重新运行 status；配置未恢复前不要执行 prepare。" >&2
      return 0
      ;;
  esac
  printf '  准备资源：%s\n' "$(bb_runtime_resource_command "$native" "$root" "$env_file" prepare "$set_id")" >&2
  echo "  prepare 完成并确认 status 为 ready 后，重新运行安装脚本并选择 2 更新，继续安装运行环境；PXDesign 补丁会在该阶段应用。" >&2
}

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
    3:download_disabled|3:awaiting_confirmation|3:source_missing|1:misconfigured)
      bb_runtime_resource_guidance "$native" "$set_id" "$root" "$env_file" "$state"
      return 10
      ;;
  esac
  echo "资源检查失败，集合 $set_id，状态 ${state:-unknown}，退出码 $rc。" >&2
  return 1
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  [[ $# == 1 && "$1" == prepare ]] || { echo 'Expected explicit prepare action' >&2; exit 2; }
  bb_runtime_prepare_tools "${HOST_ENV_PREFIX:-}"
fi
