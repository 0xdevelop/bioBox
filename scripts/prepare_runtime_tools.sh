#!/bin/bash

set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check_host_env.sh"

# 只从 uv 的普通文本中提取进度。并发下载会陆续报出新包，分母只统计已报告的包。
bb_runtime_progress() {
  local LC_ALL=C label=$1 interval=$2 started=$SECONDS last=$SECONDS
  local line before rc name size action pending=' ' finished=' ' total=0 done=0
  local download='^[[:space:]]*(Downloading|Downloaded) ([a-zA-Z0-9][a-zA-Z0-9._-]*)( \([0-9.]+[[:space:]]*([kKMGT]i?)?B\))?[[:space:]]*$'
  local summary='^(Resolved|Prepared|Installed|Checked|Audited) ([0-9]+) packages?([[:space:]]|$)'
  local build='^[[:space:]]*(Building|Built) ([a-zA-Z0-9][a-zA-Z0-9._-]*(==[a-zA-Z0-9.+_-]+)?)( @ .+)?$'
  local source='^[[:space:]]*(Updating|Updated) [^[:space:]]+ \(([0-9a-f]{40})\)$'
  while :; do
    before=$SECONDS
    rc=0
    IFS= read -r -t "$interval" line || rc=$?
    if (( rc != 0 )); then
      # Bash 3 的 read 超时和 EOF 都返回 1，Linux Bash 超时返回大于 128 的值。
      if (( rc == 1 && SECONDS - before < interval )); then break; fi
      if (( rc > 1 && rc <= 128 )); then return "$rc"; fi
    elif [[ "$line" =~ $download ]]; then
      action=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]} size=${BASH_REMATCH[3]:-}
      if [[ "$finished" != *" $name "* ]]; then
        if [[ "$pending" != *" $name "* ]]; then
          pending+="$name "
          total=$((total+1))
          if [[ "$action" == Downloading ]]; then
            echo "$label 正在下载 $name$size"
            last=$SECONDS
          fi
        fi
        if [[ "$action" == Downloaded ]]; then
          pending=${pending/ $name / }
          finished+="$name "
          done=$((done+1))
          echo "$label 下载完成 ${name}（$done/$total，按已报告的包计）"
          last=$SECONDS
        fi
      fi
    elif [[ "$line" =~ $build ]]; then
      if [[ "${BASH_REMATCH[1]}" == Building ]]; then action=正在构建; else action=构建完成; fi
      echo "$label $action ${BASH_REMATCH[2]}"
      last=$SECONDS
    elif [[ "$line" =~ $source ]]; then
      if [[ "${BASH_REMATCH[1]}" == Updating ]]; then action=正在获取; else action=已获取; fi
      echo "$label $action Git 依赖，提交 ${BASH_REMATCH[2]:0:12}"
      last=$SECONDS
    elif [[ "$line" =~ $summary ]]; then
      case "${BASH_REMATCH[1]}" in
        Resolved) action=已解析 ;;
        Prepared) action=已准备 ;;
        Installed) action=已安装 ;;
        Checked|Audited) action=已检查 ;;
      esac
      echo "$label $action ${BASH_REMATCH[2]} 个依赖包"
      last=$SECONDS
    fi
    if (( SECONDS - last >= interval )); then
      if (( done < total )); then
        echo "$label 已用 $((SECONDS-started)) 秒，下载完成 $done/$total，等待完成${pending% }"
      else
        echo "$label 已用 $((SECONDS-started)) 秒，等待新的进度消息"
      fi
      last=$SECONDS
    fi
  done
}

# 保留步骤的完整输出，终端只读进度。任一环节失败都中止准备。
bb_runtime_run_step() {
  local label="$1 step=$3" log="$2/install_$3.log" started=$SECONDS
  local -a status
  shift 3
  echo "$label 开始，日志 $log" >&2
  if [[ -L "$log" || ( -e "$log" && ! -f "$log" ) ]] || ! command install -m 0600 /dev/null "$log"; then
    echo "$label 无法创建步骤日志，取消执行" >&2
    return 1
  fi
  if "$@" 2>&1 | tee "$log" | bb_runtime_progress "$label" 15 >&2; then
    echo "$label 完成，耗时 $((SECONDS-started)) 秒" >&2
  else
    status=("${PIPESTATUS[@]}")
    echo "$label 失败，耗时 $((SECONDS-started)) 秒，命令 rc=${status[0]}" >&2
    if (( status[1] != 0 )); then echo "$label 写入日志失败" >&2; fi
    if (( status[2] != 0 )); then echo "$label 输出进度失败" >&2; fi
    return 1
  fi
}

bb_runtime_install_uv_python() {
  if [[ "$(id -u)" -eq 0 && ( -z "${SUDO_USER:-}" || "${SUDO_USER}" == "root" ) ]]; then
    log "refusing to install uv as root (uid=0) without SUDO_USER"
    return 1
  fi
  as_install_user mkdir -p "${UV_INSTALL_DIR}" "${UV_PYTHON_INSTALL_DIR}" "${UV_CACHE_DIR}" || return 1
  if [[ -z "${UV_BIN}" || ! -x "${UV_BIN}" ]]; then
    # Astral 安装器同时写入 uvx，bioBox 本身不调用它。
    [[ ! -L "$UV_INSTALL_DIR/uvx" ]] || { log "本套 uvx 是符号链接，取消写入。"; return 1; }
    log "安装本套目录内的 uv"
    as_install_user env UV_UNMANAGED_INSTALL="$UV_INSTALL_DIR" \
      bash -o pipefail -c 'curl -LsSf https://astral.sh/uv/install.sh | sh' || return 1
    log "若提示 uv、uvx 在 PATH 中重名，bioBox 将按下方绝对路径调用本套 uv。"
    pick_uv && return 0
    [[ -n "$UV_BIN" ]] || { log "本套 uv 仍缺失或无法确认版本，取消准备。"; return 1; }
  fi
  log "使用本套 uv $BB_RUNTIME_UV_VERSION（$UV_BIN）安装 Python 3.14"
  as_install_user "$UV_BIN" python install 3.14 --no-bin
}

# 检测系统条件通过后才允许写入用户工具目录，调用方复用选中的 uv。
bb_runtime_prepare_tools() {
  local PREFIX INSTALL_USER
  local HOST_ENV_PREFIX="$1" venv="${2:-}"
  bb_host_init || return 1
  bb_host_check_system || return 1
  if [[ -n "$venv" && ( -L "$venv" || -L "$venv/bin" || -e "$venv/bin/python" || -L "$venv/bin/python" ) ]]; then
    bb_host_check_venv "$PREFIX" "$venv" || return 1
  fi
  if ! check_uv; then
    bb_runtime_install_uv_python || return 1
    check_uv || return 1
  fi
  readonly UV_BIN BB_RUNTIME_PYTHON UV_INSTALL_DIR UV_PYTHON_INSTALL_DIR UV_CACHE_DIR UV_NO_CONFIG
  log "本套 uv $BB_RUNTIME_UV_VERSION 使用 $UV_BIN"
  log "本套 Python $BB_RUNTIME_PYTHON_VERSION 使用 $BB_RUNTIME_PYTHON"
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
  echo "  确认资源状态为 ready 后，重新执行原来的运行环境准备命令。" >&2
}

bb_runtime_prepare_resources() {
  local native="$1" set_id="$2" root="$3" env_file="$4"
  local args=(resource) result rc=0 state="" pattern='"state":"([^"]+)"'
  if [[ ! -x "$native" ]]; then
    echo "缺少 bioBox 资源管理程序，无法检查 ${set_id}。" >&2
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
  echo "资源检查失败，集合 ${set_id}，状态 ${state:-unknown}，退出码 ${rc}。" >&2
  return 1
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  [[ $# == 1 && "$1" == prepare ]] || { echo 'Expected explicit prepare action' >&2; exit 2; }
  bb_runtime_prepare_tools "${HOST_ENV_PREFIX:-}"
fi
