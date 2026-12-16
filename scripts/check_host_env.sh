#!/bin/bash

set -euo pipefail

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

map_ubuntu_cuda_distro() {
  UBUNTU_VERSION=""
  CUDA_DISTRO=""
  if [[ -f /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    if [[ "${ID:-}" == "ubuntu" ]]; then
      UBUNTU_VERSION="${VERSION_ID:-}"
      case "${VERSION_ID:-}" in
        24.04) CUDA_DISTRO="ubuntu2404" ;;
        22.04) CUDA_DISTRO="ubuntu2204" ;;
        *) CUDA_DISTRO="" ;;
      esac
    fi
  fi
}

# Official CUDA network-repo arch for this product arch.
# Docs: https://docs.nvidia.com/cuda/cuda-installation-guide-linux/
#   placeholders are <distro>/<arch> from the support table and the CUDA
#   downloads selector (Linux -> x86_64 or arm64-sbsa -> Ubuntu -> deb network).
# linux_amd64 uses x86_64. linux_arm64 GB10 / DGX Spark / SBSA servers use sbsa;
# do not use the ubuntu*/arm64 repo for GB10 (a different NVIDIA layout).
cuda_repo_arch() {
  case "${PRODUCT_ARCH}" in
    linux_amd64) printf '%s\n' "x86_64" ;;
    linux_arm64) printf '%s\n' "sbsa" ;;
    *) return 1 ;;
  esac
}

print_driver_instructions() {
  log "NVIDIA driver is a system-level requirement and is not bundled. This script will not apt-install it."
  log "Official Ubuntu LTS instructions (ubuntu-drivers, do not invent a third-party PPA):"
  log "  https://ubuntu.com/desktop/docs/en/latest/how-to/graphics/install-nvidia-drivers/"
  log "  sudo apt update"
  log "  sudo ubuntu-drivers list"
  log "  sudo ubuntu-drivers install"
  log "  # then reboot; confirm with: cat /proc/driver/nvidia/version   and   nvidia-smi"
  log "Official NVIDIA driver installation guide:"
  log "  https://docs.nvidia.com/datacenter/tesla/driver-installation-guide/"
  if [[ "${PRODUCT_ARCH}" == "linux_arm64" ]]; then
    log "On NVIDIA DGX Spark / GB10 (ARM64), official DGX OS 7 / Ubuntu 24.04 guidance requires the Release 580 open kernel-module family, not a generic x86_64 command:"
    log "  https://docs.nvidia.com/dgx/dgx-os-7-user-guide/additional_software.html"
    log "  # Official sequence from that guide (install the pinning package first):"
    log "  sudo apt install nvidia-driver-pinning-580"
    log "  sudo apt install nvidia-driver-580-open nvidia-modprobe nvidia-system-station"
    log "  # The same guide is the source for those package names; this script will not run them."
  fi
}

print_cuda_instructions() {
  local repo_arch
  repo_arch="$(cuda_repo_arch)"
  log "CUDA 13 toolkit / nvcc is a system-level requirement (this product uses CUDA_HOME and torch cu130). It is not bundled. This script will not apt-install it."
  log "Official CUDA Installation Guide for Linux:"
  log "  https://docs.nvidia.com/cuda/cuda-installation-guide-linux/"
  if [[ -n "${CUDA_DISTRO}" ]]; then
    log "For this host (${PRODUCT_ARCH}, Ubuntu ${UBUNTU_VERSION}, official network repo ${CUDA_DISTRO}/${repo_arch}):"
    log "  wget https://developer.download.nvidia.com/compute/cuda/repos/${CUDA_DISTRO}/${repo_arch}/cuda-keyring_1.1-1_all.deb"
    log "  sudo dpkg -i cuda-keyring_1.1-1_all.deb"
    log "  sudo apt update"
    log "  sudo apt install cuda-toolkit-13-0"
    log "  # cuda-toolkit-13-0 is the official versioned metapackage for CUDA 13.0 in that NVIDIA repo."
    log "  # The same guide's unpinned command is: sudo apt install cuda-toolkit"
    log "  # This product checks nvcc under the configured CUDA_HOME and requires release 13.x."
  else
    log "This host is not a mapped Ubuntu 22.04/24.04 release (detected ID/VERSION from /etc/os-release is not used to invent a repo path)."
    log "Use the official guide above and the CUDA downloads selector for your distribution."
    log "linux_amd64 uses the x86_64 NVIDIA repo; linux_arm64 GB10/DGX Spark/SBSA uses the sbsa repo, not ubuntu*/arm64."
  fi
}

print_uv_instructions() {
  log "uv is not in Ubuntu LTS apt; use the official standalone installer (https://docs.astral.sh/uv/getting-started/installation/)."
  log "Run the package installer or explicit runtime preparation to set up user tools."
}

owner_home() {
  local user=$1 home=""
  home=$(getent passwd "${user}" 2>/dev/null | cut -d: -f6 || true)
  if [[ -z "${home}" && "$user" == "$(id -un)" ]]; then
    home="${HOME:-}"
  fi
  if [[ -z "${home}" || "${home}" == "~${user}" ]]; then
    return 1
  fi
  printf '%s\n' "${home}"
}

resolve_prefix() {
  local user home explicit
  explicit="${HOST_ENV_PREFIX:-${BIOBOX_PREFIX:-${PROTENIX_PREFIX:-${PXDESIGN_PREFIX:-}}}}"
  if [[ "$(id -u)" -eq 0 ]]; then
    if [[ -z "${SUDO_USER:-}" || "${SUDO_USER}" == "root" ]]; then
      if [[ -z "${explicit}" ]]; then
        log "refusing to assume /root as the default prefix; run as the regular user (default is that user's ~/.bioBox) or set BIOBOX_PREFIX / HOST_ENV_PREFIX"
        return 1
      fi
      # Detection only: an explicit prefix may be inspected, but nothing is installed as root.
      INSTALL_USER="root"
      PREFIX="${explicit}"
      return 0
    fi
    if ! id -u "${SUDO_USER}" >/dev/null 2>&1 || [[ "$(id -u "${SUDO_USER}")" -eq 0 ]]; then
      log "refusing to use SUDO_USER: must be a valid regular user, not root"
      return 1
    fi
    user="${SUDO_USER}"
  else
    user="$(id -un)"
  fi
  home=$(owner_home "${user}") || {
    log "cannot resolve home directory for installation user"
    return 1
  }
  INSTALL_USER="${user}"
  PREFIX="${explicit:-${home}/.bioBox}"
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

uv_has_python_314() {
  local bin=$1
  as_install_user env UV_PYTHON_INSTALL_DIR="${UV_PYTHON_INSTALL_DIR}" UV_CACHE_DIR="${UV_CACHE_DIR}" \
    UV_OFFLINE=1 UV_PYTHON_DOWNLOADS=never UV_NO_CACHE=1 \
    "${bin}" python find 3.14 >/dev/null 2>&1
}

# Iterate candidates in-process (no process substitution) so this also works
# in sandboxes where /dev/fd -> /proc/self/fd is unavailable.
pick_uv() {
  local cand first="" seen=""
  UV_BIN=""
  for cand in \
    "${UV:-}" \
    "${UV_INSTALL_DIR}/bin/uv" \
    "${UV_INSTALL_DIR}/uv" \
    "${PREFIX}/runtime/uv/bin/uv" \
    "${HOME}/.local/bin/uv"; do
    [[ -n "${cand}" && -x "${cand}" ]] || continue
    case " ${seen} " in *" ${cand} "*) continue ;; esac
    seen="${seen} ${cand}"
    if uv_has_python_314 "${cand}"; then
      UV_BIN="${cand}"
      return 0
    fi
    if [[ -z "${first}" ]] && as_install_user "${cand}" --version >/dev/null 2>&1; then
      first="${cand}"
    fi
  done
  if command -v uv >/dev/null 2>&1; then
    cand="$(command -v uv)"
    if [[ -n "${cand}" && -x "${cand}" ]]; then
      case " ${seen} " in *" ${cand} "*) ;; *)
        if uv_has_python_314 "${cand}"; then
          UV_BIN="${cand}"
          return 0
        fi
        if [[ -z "${first}" ]] && as_install_user "${cand}" --version >/dev/null 2>&1; then
          first="${cand}"
        fi
      ;; esac
    fi
  fi
  if [[ -n "${first}" ]]; then
    UV_BIN="${first}"
    return 1
  fi
  return 1
}

check_driver() {
  if command -v nvidia-smi >/dev/null 2>&1; then
    if nvidia-smi -L 2>/dev/null | grep -E '^GPU [0-9]+:' >/dev/null; then
      log "NVIDIA driver and device: ok"
      return 0
    fi
  elif [[ -r /proc/driver/nvidia/version ]] && compgen -G '/proc/driver/nvidia/gpus/*' >/dev/null; then
    log "NVIDIA driver and device: detected via procfs"
    return 0
  fi
  log "NVIDIA driver or device: unavailable"
  print_driver_instructions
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
  print_cuda_instructions
  return 1
}

check_uv() {
  if pick_uv && [[ -n "$UV_BIN" ]]; then
    log "uv + Python 3.14: ok"
    return 0
  fi
  if [[ -n "$UV_BIN" ]]; then
    log "uv + Python 3.14: Python 3.14 unavailable"
  else
    log "uv + Python 3.14: missing"
  fi
  return 1
}

bb_host_init() {
  CUDA_HOME="${CUDA_HOME:-/usr/local/cuda-13.0}"
  map_product_arch || return 1
  map_ubuntu_cuda_distro
  resolve_prefix || return 1
  UV_INSTALL_DIR="${UV_INSTALL_DIR:-$PREFIX/runtime/uv}"
  UV_PYTHON_INSTALL_DIR="${UV_PYTHON_INSTALL_DIR:-$PREFIX/runtime/uv/python}"
  UV_CACHE_DIR="${UV_CACHE_DIR:-$PREFIX/runtime/uv/cache}"
  log "product_arch=$PRODUCT_ARCH ubuntu=${UBUNTU_VERSION:-unknown}"
}

bb_host_check_system() {
  local rc=0
  check_driver || rc=1
  check_cuda || rc=1
  return "$rc"
}

bb_host_check() {
  local rc=0
  [[ $# -le 1 ]] || { bb_host_usage >&2; return 2; }
  case "${1:-check}" in
    -h|--help) bb_host_usage; return ;;
    check) ;;
    *) bb_host_usage >&2; return 2 ;;
  esac
  bb_host_init || return 1
  bb_host_check_system || rc=1
  if ! check_uv; then
    print_uv_instructions
    rc=1
  fi
  if [[ "$rc" == 0 ]]; then
    log "all required host checks passed"
  else
    log "host environment is not ready"
  fi
  return "$rc"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  bb_host_check "$@"
fi
