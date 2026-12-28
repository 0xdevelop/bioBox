#!/bin/bash

set -euo pipefail

# 仓内取预构建输出，离仓只读本包记录。均按数据读取，不执行文件内容。
bb_host_load_versions() {
  local dir file line value uv="" python=""
  unset BB_HOST_UV_PIN BB_HOST_PYTHON_PIN
  dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || return 1
  if [[ -f "$dir/install_bioBox.sh" || "${dir##*/}" != scripts ]]; then
    file="$dir/BUILD_INFO.txt"
  elif [[ -f "$dir/gen_pre_build_config.go" ]]; then
    file="$dir/../bb_build/gen_runtime_versions.env"
  else
    file="$dir/../BUILD_INFO.txt"
  fi
  local exact='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
  if [[ -f "$file" && ! -L "$file" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      value=${line#*=}
      case "${line%%=*}" in
        uv_version) [[ -z "$uv" && "$value" =~ $exact ]] || return 1; uv="$value" ;;
        python_version) [[ -z "$python" && "$value" == 3.* && "$value" =~ $exact ]] || return 1; python="$value" ;;
      esac
    done < "$file"
  fi
  [[ -n "$uv" && -n "$python" ]] || return 1
  BB_HOST_UV_PIN="$uv"
  BB_HOST_PYTHON_PIN="$python"
}

bb_host_usage() {
  cat <<'USAGE'
Usage: ./check_host_env.sh [check]
Read-only host check. Missing requirements return a non-zero exit code.
Use the installer or the explicit runtime preparation entry for setup.
USAGE
}

log() { printf '[host-env] %s\n' "$*"; }

map_product_arch() {
  local os machine
  os="$(uname -s)"
  machine="$(uname -m)"
  case "${os}" in
    Linux) ;;
    *)
      log "unsupported OS from uname -s: ${os} (need Linux; product arch is linux_amd64 or linux_arm64)"
      return 1
      ;;
  esac
  case "${machine}" in
    x86_64|amd64) PRODUCT_ARCH="linux_amd64" ;;
    aarch64|arm64) PRODUCT_ARCH="linux_arm64" ;;
    *)
      log "unsupported machine from uname -m: ${machine} (need x86_64 or aarch64, product names linux_amd64 / linux_arm64)"
      return 1
      ;;
  esac
}

bb_host_detect_system() {
  local root="${1%/}" ID="" VERSION_ID=""
  BB_HOST_PLATFORM=linux
  UBUNTU_VERSION=""
  if [[ -r "$root/etc/os-release" ]]; then
    # shellcheck source=/etc/os-release
    . "$root/etc/os-release"
    if [[ "$ID" == ubuntu ]]; then
      BB_HOST_PLATFORM=ubuntu
      UBUNTU_VERSION="$VERSION_ID"
    fi
  fi
  # DGX OS 也会报告 Ubuntu；只有机型标识能确认 Spark。
  if [[ "$PRODUCT_ARCH" == linux_arm64 ]] &&
     grep -aiEq '^(NVIDIA[ _-]+)?DGX[ _-]+Spark([^[:alnum:]]|$)' \
       "$root/sys/class/dmi/id/product_name" "$root/proc/device-tree/model" 2>/dev/null; then
    BB_HOST_PLATFORM=dgx-spark
  elif [[ -f "$root/etc/dgx-release" ]]; then
    BB_HOST_PLATFORM=dgx-os
  fi
}

bb_host_system_guidance() {
  local driver_rc=$1 cuda_rc=$2
  log "系统检查未通过。bioBox 不会安装驱动、修改软件源或更新系统。"
  # nvidia-smi 返回 4 只表明权限不足，不能据此建议更换驱动。
  if (( driver_rc == 4 && cuda_rc == 0 )); then
    return 0
  fi
  if (( cuda_rc != 0 )); then
    log "请检查 CUDA_HOME 和 PATH，确认 nvcc --version 显示 CUDA 13.x。"
  fi
  case "$BB_HOST_PLATFORM" in
    dgx-spark)
      log "DGX Spark Founders Edition 请优先通过 DGX Dashboard 检查 DGX OS 更新。其他机型请按厂商说明处理。"
      log "https://docs.nvidia.com/dgx/dgx-spark/os-and-component-update.html"
      return ;;
    dgx-os)
      log "请按本机 DGX OS 版本和机型的系统更新指南处理。https://docs.nvidia.com/dgx/"
      return ;;
  esac
  if (( driver_rc != 0 && driver_rc != 4 )); then
    if [[ "$BB_HOST_PLATFORM" == ubuntu ]]; then
      log "Ubuntu 可用 ubuntu-drivers list 查看适用驱动。请确认当前内核有匹配的驱动模块。"
      log "https://ubuntu.com/server/docs/how-to/graphics/install-nvidia-drivers/"
    else
      log "请按宿主系统的驱动指南检查。https://docs.nvidia.com/datacenter/tesla/driver-installation-guide/"
    fi
  fi
  if (( cuda_rc != 0 )); then
    case "$PRODUCT_ARCH" in
      linux_amd64) log "请按发行版选择 x86_64 的 CUDA 13 工具链。" ;;
      linux_arm64) log "请核对 ARM64 平台类型，按厂商指南选择匹配的 CUDA 13 工具链。SBSA 和 Jetson 的软件源有所不同。" ;;
    esac
    log "https://docs.nvidia.com/cuda/cuda-installation-guide-linux/"
  fi
}

print_uv_instructions() {
  if [[ -z "$UV_BIN" ]]; then
    log "uv 官方安装说明 https://docs.astral.sh/uv/getting-started/installation/"
    log "安装器会在本套安装目录内准备 uv $BB_HOST_UV_PIN 和 Python $BB_HOST_PYTHON_PIN。"
  else
    log "已找到 uv $BB_HOST_UV_PIN。安装器会用它补齐本套目录内的 Python $BB_HOST_PYTHON_PIN。"
  fi
}

resolve_prefix() {
  PREFIX="${HOST_ENV_PREFIX:-}"
  [[ "$PREFIX" == /* && "$PREFIX" != / ]] || { log "工具目录需要明确的套件版本前缀。"; return 1; }
  if [[ "$(id -u)" -eq 0 ]]; then
    if [[ -z "${SUDO_USER:-}" || "${SUDO_USER}" == "root" ]]; then
      # Detection only: an explicit prefix may be inspected, but nothing is installed as root.
      INSTALL_USER="root"
      return 0
    fi
    if ! id -u "${SUDO_USER}" >/dev/null 2>&1 || [[ "$(id -u "${SUDO_USER}")" -eq 0 ]]; then
      log "refusing to use SUDO_USER: must be a valid regular user, not root"
      return 1
    fi
    INSTALL_USER="${SUDO_USER}"
  else
    INSTALL_USER="$(id -un)"
  fi
}

as_install_user() {
  if [[ "$(id -u)" -eq 0 ]]; then
    if command -v runuser >/dev/null 2>&1; then
      runuser -u "${INSTALL_USER}" -- "$@"
    else
      su -s /bin/bash "${INSTALL_USER}" -c 'exec "$@"' -- "$@"
    fi
  else
    "$@"
  fi
}

bb_host_check_tool_paths() {
  local root=$1 tools="${1%/}/runtime/uv" path
  for path in "$root" "$root/runtime" "$tools" "$tools/bin" "$tools/uv" "$tools/bin/uv" \
    "$tools/python" "$tools/cache"; do
    if [[ -L "$path" ]]; then
      log "本套工具路径包含符号链接，拒绝跨目录使用。" >&2
      return 1
    fi
  done
}

# 返回本套托管解释器的真实路径。虚拟环境里的 python 通常是指向它的链接。
bb_host_python_path() {
  local path
  path=$(readlink -f "$2" 2>/dev/null) || return 1
  [[ "$path" == "${1%/}/runtime/uv/python/"* && -f "$path" && -x "$path" ]] || return 1
  printf '%s\n' "$path"
}

# 新建、复用和回退时都核对解释器的实际归属，允许 venv 内正常的 Python 链接。
bb_host_check_venv() {
  local root=$1 venv=$2 expected=${3:-} actual
  bb_host_check_tool_paths "$root" || return 1
  if [[ -L "$venv" || -L "$venv/bin" ]] || ! actual=$(bb_host_python_path "$root" "$venv/bin/python"); then
    log "虚拟环境未绑定本套托管的 Python，拒绝使用。请在本套目录重新准备运行环境。" >&2
    return 1
  fi
  # 回退只核对原环境的归属。准备新版本时还要与本次选定的解释器一致。
  if [[ -n "$expected" && "$actual" != "$expected" ]]; then
    log "虚拟环境未使用本次选定的 Python $BB_HOST_PYTHON_PIN，已保留原环境，请重新创建虚拟环境。" >&2
    return 1
  fi
}

# 返回解释器所属的工具根。仅检查已安装的旧整合版本时传入第二个参数。
bb_host_release_tool_root() {
  local rel=$1 root=$1 legacy=${2:-} scope=""
  if [[ -e "$rel/BUILD_INFO.txt" || -L "$rel/BUILD_INFO.txt" ]]; then
    [[ -f "$rel/BUILD_INFO.txt" && ! -L "$rel/BUILD_INFO.txt" ]] || return 1
    scope="$(sed -n '/^uv_scope=/p' "$rel/BUILD_INFO.txt")" || return 1
    [[ -z "$scope" || "$scope" == uv_scope=release ]] || return 1
  fi
  if [[ -z "$scope" && -n "$legacy" && ! -e "$rel/runtime" && ! -L "$rel/runtime" ]]; then
    root="$legacy"
  fi
  bb_host_check_venv "$root" "$rel/venv" || return 1
  printf '%s\n' "$root"
}

# 安装包和已安装版本都以各自的 BUILD_INFO.txt 核对清单，不能借用另一版本。
bb_host_check_lock() {
  local file=$1 info=$2 want got
  [[ -f "$file" && ! -L "$file" && -f "$info" && ! -L "$info" ]] || return 1
  want=$(sed -n 's/^dependency_lock_sha256=//p' "$info") || return 1
  got=$(sha256sum < "$file") || return 1
  [[ "$want" =~ ^[0-9a-f]{64}$ && "${got%% *}" == "$want" ]]
}

# 离线比对实际安装清单。套件自身由源码提交和原有入口自检覆盖。
bb_host_check_dependencies() {
  local app=$1 root=$2 python=$3 lock=$4 uv="" cand expected actual
  bb_host_check_tool_paths "$root" || return 1
  for cand in "$root/runtime/uv/uv" "$root/runtime/uv/bin/uv"; do
    [[ -x "$cand" && -f "$cand" && ! -L "$cand" && ! -L "${cand%/*}" ]] || continue
    uv=$cand
    break
  done
  [[ -n "$uv" ]] || { log "$app 找不到本套 uv，无法核对依赖。" >&2; return 1; }
  expected=$(awk '/^# git / {sub(/^# git /,""); print; next} /^[^#]/ {print $1}' "$lock" | LC_ALL=C sort) || return 1
  # status 和 rollback 不经过工具初始化。显式 UV_CONFIG_FILE 即使有 --no-config 也会被读取。
  actual=$(env -i TMPDIR="${TMPDIR:-/tmp}" "$uv" --no-config --offline --no-cache pip freeze \
    --python "$python" --exclude "$app" | LC_ALL=C sort) || return 1
  if [[ -z "$expected" || "$expected" != "$actual" ]]; then
    log "$app 已安装的依赖与本版本锁定清单不符，不能复用。" >&2
    return 1
  fi
}

# 同时识别既有的两种本地布局。
pick_uv() {
  local cand python report
  local uv_version='^uv ([0-9]+\.[0-9]+\.[0-9]+[a-zA-Z0-9.+-]*)([[:blank:]]|$)'
  UV_BIN=""
  BB_RUNTIME_PYTHON=""
  BB_RUNTIME_UV_VERSION=""
  BB_RUNTIME_PYTHON_VERSION=""
  for cand in "$UV_INSTALL_DIR/uv" "$UV_INSTALL_DIR/bin/uv"; do
    [[ -f "$cand" && -x "$cand" && ! -L "$cand" ]] || continue
    report=$(as_install_user "$cand" --version 2>/dev/null) || continue
    [[ "$report" =~ $uv_version ]] || continue
    if [[ "${BASH_REMATCH[1]}" != "$BB_HOST_UV_PIN" ]]; then
      log "本套 uv 版本为 ${BASH_REMATCH[1]}，本包要求 $BB_HOST_UV_PIN。"
      continue
    fi
    UV_BIN="$cand"
    BB_RUNTIME_UV_VERSION="${BASH_REMATCH[1]}"
    python=$(as_install_user env UV_OFFLINE=1 UV_PYTHON_DOWNLOADS=never UV_NO_CACHE=1 \
      "$cand" python find "$BB_HOST_PYTHON_PIN" --managed-python --no-project --no-config 2>/dev/null) || continue
    python=$(bb_host_python_path "$PREFIX" "$python") || continue
    report=$(as_install_user "$python" --version 2>/dev/null) || continue
    [[ "$report" == "Python $BB_HOST_PYTHON_PIN" ]] || continue
    BB_RUNTIME_PYTHON="$python"
    BB_RUNTIME_PYTHON_VERSION="${report#Python }"
    return 0
  done
  return 1
}

check_driver() {
  local report rc=0
  if ! command -v nvidia-smi >/dev/null 2>&1; then
    if [[ -r /proc/driver/nvidia/version ]] && compgen -G '/proc/driver/nvidia/gpus/*' >/dev/null; then
      log "NVIDIA driver and device: detected via procfs"
      return 0
    fi
    log "NVIDIA driver or device: unavailable"
    log "未找到 nvidia-smi，无法通过 /proc 确认驱动和设备。"
    return 1
  fi
  # 原始输出可能带 GPU UUID、主机路径等信息，只报告检测结果。
  report=$(LC_ALL=C nvidia-smi -L 2>&1) || rc=$?
  if (( rc == 0 )) && [[ "$report" =~ (^|$'\n')GPU\ [0-9]+: ]]; then
    log "NVIDIA driver and device: ok"
    return 0
  fi
  log "NVIDIA driver or device: unavailable"
  if [[ "$report" == *"Driver/library version mismatch"* ]]; then
    log "nvidia-smi -L 返回 ${rc}，NVML 用户态库与已加载的驱动版本不一致。"
  else
    case "$rc" in
      0) log "nvidia-smi -L 未列出 GPU，请检查设备是否对当前用户可见。" ;;
      4)
        log "nvidia-smi -L 返回 4，当前用户无权访问设备或执行此操作。请先核对 GPU 访问权限。"
        return 4 ;;
      9)
        log "nvidia-smi -L 返回 9，NVIDIA 驱动未加载。"
        if command -v modinfo >/dev/null 2>&1; then
          if modinfo -k "$(uname -r)" nvidia >/dev/null 2>&1; then
            log "当前内核有 nvidia 模块，请检查模块加载日志。"
          else
            log 'modinfo 未查到当前内核对应的 nvidia 模块。可复核 modinfo -k "$(uname -r)" nvidia'
          fi
        fi ;;
      12) log "nvidia-smi -L 返回 12，无法找到或加载 NVML 用户态库。" ;;
      *) log "nvidia-smi -L 返回 ${rc}，请在本机运行该命令查看具体错误。" ;;
    esac
  fi
  return 1
}

check_cuda() {
  local nvcc="" ver=""
  if [[ -x "${CUDA_HOME}/bin/nvcc" ]]; then
    nvcc="${CUDA_HOME}/bin/nvcc"
  elif command -v nvcc >/dev/null 2>&1; then
    nvcc="$(command -v nvcc)"
  fi
  if [[ -n "${nvcc}" ]]; then
    ver="$("${nvcc}" --version 2>/dev/null | tr -d '\r' || true)"
    if printf '%s\n' "${ver}" | grep -Eq 'release 13(\.|$)'; then
      log "CUDA 13 toolkit (nvcc): ok ($(printf '%s\n' "${ver}" | grep -Eo 'release 13[0-9.]*' | head -n 1))"
      return 0
    fi
    log "CUDA 13 toolkit (nvcc): incompatible version"
  else
    log "CUDA 13 toolkit (nvcc): missing"
  fi
  return 1
}

check_uv() {
  if pick_uv && [[ -n "$UV_BIN" ]]; then
    log "uv $BB_HOST_UV_PIN + Python $BB_HOST_PYTHON_PIN: ok"
    return 0
  fi
  if [[ -n "$UV_BIN" ]]; then
    log "uv $BB_HOST_UV_PIN: Python $BB_HOST_PYTHON_PIN unavailable"
  else
    log "uv $BB_HOST_UV_PIN + Python $BB_HOST_PYTHON_PIN: missing"
  fi
  return 1
}

bb_host_init_system() {
  bb_host_load_versions || { log "uv 或 Python 版本记录缺失、无效或重复。请完整解压同一版本的安装包，源码目录请重新生成预构建配置。"; return 1; }
  CUDA_HOME="${CUDA_HOME:-/usr/local/cuda-13.0}"
  map_product_arch || return 1
  bb_host_detect_system /
  log "product_arch=$PRODUCT_ARCH platform=$BB_HOST_PLATFORM${UBUNTU_VERSION:+ ubuntu=$UBUNTU_VERSION}"
}

bb_host_init() {
  bb_host_init_system || return 1
  bb_host_init_tools
}

bb_host_init_tools() {
  resolve_prefix || return 1
  bb_host_check_tool_paths "$PREFIX" || return 1
  # 不继承调用者的工具、虚拟环境、缓存或 Python 搜索路径。
  unset UV UV_BIN BB_RUNTIME_PYTHON UV_PYTHON UV_CONFIG_FILE UV_PROJECT_ENVIRONMENT UV_UNMANAGED_INSTALL \
    UV_SYSTEM_PYTHON UV_PYTHON_PREFERENCE UV_NO_MANAGED_PYTHON UV_NO_CACHE VIRTUAL_ENV CONDA_PREFIX PYTHONHOME PYTHONPATH
  unset UV_CONSTRAINT UV_BUILD_CONSTRAINT UV_OVERRIDE UV_REQUIREMENT UV_INDEX UV_DEFAULT_INDEX UV_INDEX_URL \
    UV_EXTRA_INDEX_URL UV_FIND_LINKS UV_TARGET UV_PREFIX UV_NO_VERIFY_HASHES UV_NO_VERIFY_BUILD_HASHES \
    UV_NO_BUILD_ISOLATION UV_NO_BUILD_ISOLATION_PACKAGE UV_VENV_SEED UV_PYTHON_PLATFORM
  UV_INSTALL_DIR="${PREFIX%/}/runtime/uv"
  export UV_PYTHON_INSTALL_DIR="$UV_INSTALL_DIR/python" UV_CACHE_DIR="$UV_INSTALL_DIR/cache"
  # 补丁和依赖写入只作用于当前 venv，不与安装缓存共享可写文件。
  export UV_LINK_MODE=copy UV_NO_CONFIG=1 PYTHONNOUSERSITE=1
}

bb_host_check_system() {
  local driver_rc=0 cuda_rc=0
  check_driver || driver_rc=$?
  check_cuda || cuda_rc=$?
  if (( driver_rc != 0 || cuda_rc != 0 )); then
    bb_host_system_guidance "$driver_rc" "$cuda_rc"
    return 1
  fi
}

bb_host_check() {
  local rc=0
  [[ $# -le 1 ]] || { bb_host_usage >&2; return 2; }
  case "${1:-check}" in
    -h|--help) bb_host_usage; return ;;
    check) ;;
    *) bb_host_usage >&2; return 2 ;;
  esac
  if [[ -z "${HOST_ENV_PREFIX:-}" ]]; then
    bb_host_init_system || return 1
    bb_host_check_system || return 1
    log "宿主检查通过，uv 与 Python 由各套件按版本检查。"
    return 0
  fi
  bb_host_init || return 1
  bb_host_check_system || rc=1
  if ! check_uv; then
    if (( rc == 0 )); then
      log "系统项已通过，本套工具缺失或版本不符。可继续运行安装脚本。"
    else
      log "请先解决系统项，再运行安装脚本。"
    fi
    print_uv_instructions
    return 1
  fi
  (( rc == 0 )) || return 1
  log "all required host checks passed"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  bb_host_check "$@"
fi
