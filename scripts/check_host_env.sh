#!/bin/bash
# Host-environment preflight for bioBox / Protenix / PXDesign.
# Default (check): detect only, print each item, and exit non-zero if a
# required dependency is missing. Missing system packages (NVIDIA driver,
# CUDA 13 toolkit/nvcc) get official apt/LTS instructions only; this script
# never apt-installs them, never uses Docker/conda, never tags or releases,
# and never writes or overwrites conf/config.yaml.
# Mode "install": same detection; still never apt-installs system packages;
# if uv (able to resolve Python 3.14) is missing, install uv with the official
# standalone installer into a user-writable prefix and say what is being
# installed and where. uv is not in Ubuntu LTS apt; do not invent an apt
# package, and do not install uv as root.
set -euo pipefail

TAG="[host-env]"
MODE="check"
CUDA_HOME="${CUDA_HOME:-/usr/local/cuda-13.0}"

usage() {
  cat <<'USAGE'
Usage:
  bash ./scripts/check_host_env.sh
  bash ./scripts/check_host_env.sh check
  bash ./scripts/check_host_env.sh install
  ./check_host_env.sh [check|install]     # unzipped release package
  bash ./scripts/check_host_env.sh --help

check   (default) Detect and print each item. Missing required dependencies
        exit non-zero. System-level gaps print official install instructions
        only; nothing is installed.
install Same detection. Still never apt-installs NVIDIA drivers or the CUDA
        toolkit. If uv / Python 3.14 is missing, install them with the official
        uv installer into a user-writable prefix (BIOBOX_PREFIX, or
        PROTENIX_PREFIX / PXDESIGN_PREFIX, or that user's ~/.bioBox).

Environment:
  BIOBOX_PREFIX / HOST_ENV_PREFIX   uv install prefix (preferred)
  CUDA_HOME                         default /usr/local/cuda-13.0
  UV                                existing uv binary to reuse if it can
                                    resolve Python 3.14
USAGE
}

log() { printf '%s %s\n' "${TAG}" "$*"; }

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
  UNAME_M="${machine}"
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

is_gb10() {
  if command -v nvidia-smi >/dev/null 2>&1; then
    nvidia-smi -L 2>/dev/null | grep -Eq 'GB10|DGX Spark' && return 0
  fi
  if command -v lspci >/dev/null 2>&1; then
    lspci 2>/dev/null | grep -Eq 'GB10|DGX Spark' && return 0
  fi
  [[ -f /etc/dgx-release ]] && return 0
  return 1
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
  log "CUDA 13 toolkit / nvcc is a system-level requirement (this product uses CUDA_HOME=${CUDA_HOME} and torch cu130). It is not bundled. This script will not apt-install it."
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
    log "  # This product checks nvcc under ${CUDA_HOME} (override with CUDA_HOME) and requires release 13.x."
  else
    log "This host is not a mapped Ubuntu 22.04/24.04 release (detected ID/VERSION from /etc/os-release is not used to invent a repo path)."
    log "Use the official guide above and the CUDA downloads selector for your distribution."
    log "linux_amd64 uses the x86_64 NVIDIA repo; linux_arm64 GB10/DGX Spark/SBSA uses the sbsa repo, not ubuntu*/arm64."
  fi
}

print_uv_instructions() {
  log "uv is not in Ubuntu LTS apt; use the official standalone installer (https://docs.astral.sh/uv/getting-started/installation/)."
  log "  curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR=\"${UV_INSTALL_DIR}\" UV_NO_MODIFY_PATH=1 sh"
  log "  # then: UV_PYTHON_INSTALL_DIR=\"${UV_PYTHON_INSTALL_DIR}\" \"${UV_INSTALL_DIR}/bin/uv\" python install 3.14"
  log "Or run: bash $0 install"
}

owner_home() {
  local user=$1 home=""
  home=$(getent passwd "${user}" 2>/dev/null | cut -d: -f6 || true)
  if [[ -z "${home}" ]]; then
    home=$(eval "echo ~${user}")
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
      if [[ "${MODE}" == "install" ]]; then
        log "refusing to install uv as root without SUDO_USER; run as a regular user"
        return 1
      fi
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
      log "refusing to use SUDO_USER=${SUDO_USER}: must be a valid regular user, not root"
      return 1
    fi
    user="${SUDO_USER}"
  else
    user="$(id -un)"
  fi
  home=$(owner_home "${user}") || {
    log "cannot resolve home directory for user ${user}"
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
  DRIVER_OK=0
  if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1; then
    local info
    info="$(nvidia-smi -L 2>/dev/null | head -n 1 | tr -d '\r')"
    log "NVIDIA driver: ok (${info:-nvidia-smi})"
    DRIVER_OK=1
    return 0
  fi
  if [[ -r /proc/driver/nvidia/version ]]; then
    log "NVIDIA driver: ok ($(tr -s ' ' < /proc/driver/nvidia/version | head -n 1))"
    DRIVER_OK=1
    return 0
  fi
  log "NVIDIA driver: missing (nvidia-smi /proc/driver/nvidia/version)"
  print_driver_instructions
  return 1
}

check_cuda() {
  CUDA_OK=0
  local nvcc="" ver=""
  if [[ -x "${CUDA_HOME}/bin/nvcc" ]]; then
    nvcc="${CUDA_HOME}/bin/nvcc"
  elif command -v nvcc >/dev/null 2>&1; then
    nvcc="$(command -v nvcc)"
  fi
  if [[ -n "${nvcc}" ]]; then
    ver="$("${nvcc}" --version 2>/dev/null | tr -d '\r' || true)"
    if printf '%s\n' "${ver}" | grep -Eq 'release 13(\.|$)'; then
      log "CUDA 13 toolkit (nvcc): ok (${nvcc}; $(printf '%s\n' "${ver}" | grep -Eo 'release 13[0-9.]*' | head -n 1))"
      CUDA_OK=1
      return 0
    fi
    log "CUDA 13 toolkit (nvcc): found ${nvcc} but not CUDA 13 (${ver:-unknown version})"
  else
    log "CUDA 13 toolkit (nvcc): missing (looked at ${CUDA_HOME}/bin/nvcc and PATH)"
  fi
  print_cuda_instructions
  return 1
}

check_uv() {
  UV_OK=0
  if pick_uv && [[ -n "${UV_BIN}" ]]; then
    log "uv + Python 3.14: ok (${UV_BIN}; $("${UV_BIN}" --version 2>/dev/null | head -n 1); python=$("${UV_BIN}" python find 3.14 2>/dev/null | head -n 1))"
    UV_OK=1
    return 0
  fi
  if [[ -n "${UV_BIN}" ]]; then
    log "uv + Python 3.14: uv present (${UV_BIN}) but Python 3.14 is not resolved"
  else
    log "uv + Python 3.14: missing"
  fi
  return 1
}

install_uv_python() {
  if [[ "$(id -u)" -eq 0 && ( -z "${SUDO_USER:-}" || "${SUDO_USER}" == "root" ) ]]; then
    log "refusing to install uv as root (uid=0) without SUDO_USER"
    return 1
  fi
  as_install_user mkdir -p "${UV_INSTALL_DIR}" "${UV_PYTHON_INSTALL_DIR}" "${UV_CACHE_DIR}"
  if [[ -z "${UV_BIN}" || ! -x "${UV_BIN}" ]]; then
    log "installing uv with the official installer to ${UV_INSTALL_DIR} (UV_NO_MODIFY_PATH=1; not an apt package, not as root)"
    as_install_user env UV_INSTALL_DIR="${UV_INSTALL_DIR}" UV_NO_MODIFY_PATH=1 \
      sh -c 'curl -LsSf https://astral.sh/uv/install.sh | sh'
    if [[ -x "${UV_INSTALL_DIR}/bin/uv" ]]; then
      UV_BIN="${UV_INSTALL_DIR}/bin/uv"
    elif [[ -x "${UV_INSTALL_DIR}/uv" ]]; then
      UV_BIN="${UV_INSTALL_DIR}/uv"
    else
      log "official uv installer finished but uv was not found under ${UV_INSTALL_DIR}"
      return 1
    fi
    log "installed uv: ${UV_BIN} ($("${UV_BIN}" --version 2>/dev/null | head -n 1))"
  fi
  log "installing Python 3.14 with ${UV_BIN} python install 3.14 (UV_PYTHON_INSTALL_DIR=${UV_PYTHON_INSTALL_DIR})"
  as_install_user env UV_PYTHON_INSTALL_DIR="${UV_PYTHON_INSTALL_DIR}" UV_CACHE_DIR="${UV_CACHE_DIR}" \
    "${UV_BIN}" python install 3.14
  if ! uv_has_python_314 "${UV_BIN}"; then
    log "uv is installed but still cannot resolve Python 3.14"
    return 1
  fi
  log "Python 3.14 ready: $("${UV_BIN}" python find 3.14)"
}

run() {
  case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    ""|check) MODE="check" ;;
    install) MODE="install" ;;
    *)
      log "unknown argument: $1"
      usage >&2
      exit 2
      ;;
  esac

  map_product_arch
  map_ubuntu_cuda_distro
  resolve_prefix
  UV_INSTALL_DIR="${UV_INSTALL_DIR:-${PREFIX}/runtime/uv}"
  UV_PYTHON_INSTALL_DIR="${UV_PYTHON_INSTALL_DIR:-${PREFIX}/runtime/uv/python}"
  UV_CACHE_DIR="${UV_CACHE_DIR:-${PREFIX}/runtime/uv/cache}"

  log "os=$(uname -s) product_arch=${PRODUCT_ARCH} uname_m=${UNAME_M} ubuntu=${UBUNTU_VERSION:-unknown} prefix=${PREFIX} mode=${MODE}"
  if is_gb10; then
    log "gpu: NVIDIA GB10 / DGX Spark detected"
  fi

  local rc=0
  check_driver || rc=1
  check_cuda || rc=1
  if ! check_uv; then
    if [[ "${MODE}" == "install" ]]; then
      if install_uv_python && check_uv; then
        :
      else
        print_uv_instructions
        rc=1
      fi
    else
      print_uv_instructions
      rc=1
    fi
  fi

  if [[ "${rc}" -eq 0 ]]; then
    log "all required host checks passed"
  else
    log "host environment is not ready (see missing items above)"
  fi
  exit "${rc}"
}

run "${1:-}"
