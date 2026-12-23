#!/bin/bash

set -euo pipefail

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${_SCRIPT_DIR}/../../repo_src_defaults.sh" ]]; then
  ROOT="$(cd "${_SCRIPT_DIR}/../../.." && pwd)"
  SCRIPTS_DIR="${ROOT}/scripts"
else
  ROOT="$(cd "${_SCRIPT_DIR}/.." && pwd)"
  SCRIPTS_DIR="${ROOT}/scripts"
fi
# shellcheck disable=SC1091
# Managed weights use the native controller; no shell copy/downloader is sourced.
if [[ -f "${SCRIPTS_DIR}/repo_src_defaults.sh" ]]; then
  # shellcheck disable=SC1091
  source "${SCRIPTS_DIR}/repo_src_defaults.sh"
fi

if [[ -n "${PREFIX_ROOT:-}" ]]; then
  PREFIX="${PXDESIGN_PREFIX:-${PREFIX_ROOT}/pxdesign}"
else
  PREFIX="${PXDESIGN_PREFIX:-${ROOT}/bb_prefix/pxdesign}"
fi

PINNED_PROTENIX_REF="${PINNED_PROTENIX_REF:-d18aa1daadd02a001b32bc7fa2278fc8a2f8f025}"
PXDBENCH_REF="${PXDBENCH_REF:-f6d0d72496c23ca1374df5943754f3454ae8c549}"
COLABDESIGN_REF="${COLABDESIGN_REF:-8fd167defd1b0f98e29f00584ff4f3987e6935dc}"
if [[ -n "${PXDESIGN_OVERRIDES:-}" ]]; then
  OVERRIDES="${PXDESIGN_OVERRIDES}"
elif [[ -f "${ROOT}/bb_suites/pxdesign/deps.txt" ]]; then
  OVERRIDES="${ROOT}/bb_suites/pxdesign/deps.txt"
else
  OVERRIDES="${ROOT}/deps/pxdesign.txt"
fi
TORCH_INDEX_URL="${TORCH_INDEX_URL:-https://download.pytorch.org/whl/cu130}"
PYPI_INDEX_URL="${PYPI_INDEX_URL:-https://pypi.org/simple}"
export CUDA_HOME="${CUDA_HOME:-/usr/local/cuda-13.0}"
VENV="${PREFIX}/venv"
LOG_DIR="${PREFIX}/logs"
TAG="[prepare_runtime_pxdesign]"

die() { echo "${TAG} FAIL: $*" >&2; exit 1; }

resolve_src() {
  if [[ -n "${PXDESIGN_SRC:-}" ]]; then
    SRC="${PXDESIGN_SRC}"
    SRC_MODE="${PXDESIGN_SRC_MODE:-copy}"
    return 0
  fi
  if [[ -f "${ROOT}/src/SRC_SHA" && -f "${ROOT}/src/pxdesign/setup.py" ]]; then
    SRC="${ROOT}/src/pxdesign"
    SRC_MODE=copy
    SRC_SHA_FILE="${ROOT}/src/SRC_SHA"
    return 0
  fi
  if [[ -n "${REPO_PXDESIGN_SRC:-}" && -f "${REPO_PXDESIGN_SRC}/setup.py" ]]; then
    SRC="${REPO_PXDESIGN_SRC}"
    SRC_MODE=git
    return 0
  fi
  die "no PXDesign source (set PXDESIGN_SRC, or use a release package with src/pxdesign)"
}

resolve_src_sha() {
  if [[ -n "${SRC_SHA:-}" ]]; then
    return 0
  fi
  if [[ -n "${SRC_SHA_FILE:-}" ]]; then
    SRC_SHA="$(tr -d '[:space:]' < "${SRC_SHA_FILE}")"
    [[ -n "${SRC_SHA}" ]] || die "empty ${SRC_SHA_FILE}"
    return 0
  fi
  if [[ "${SRC_MODE}" == git ]]; then
    SRC_SHA="$(git -C "${SRC}" rev-parse HEAD)"
    return 0
  fi
  die "cannot determine source SHA for ${SRC}"
}

stage_upstream_src() {
  if [[ -f "${STAGE}/setup.py" ]]; then
    return 0
  fi
  rm -rf "${STAGE}.partial"
  mkdir -p "${STAGE}.partial"
  case "${SRC_MODE}" in
    git)
      # 显式 Git 来源只导出指定目录对应的树，绝不导出包含它的整个仓库。
      local relative tree git_root
      git_root="$(git -C "${SRC}" rev-parse --show-toplevel)"
      relative="$(git -C "${SRC}" rev-parse --show-prefix)"
      tree="${SRC_SHA}${relative:+:${relative%/}}"
      git -C "${git_root}" archive --format=tar "${tree}" | tar -x -C "${STAGE}.partial"
      ;;
    copy)
      # 包内快照始终复制；所在目录是不是 Git 仓库不改变行为。
      tar -C "${SRC}" --exclude=./.git -cf - . | tar -x -C "${STAGE}.partial"
      ;;
    *) die "invalid PXDESIGN_SRC_MODE: ${SRC_MODE} (expected copy or git)" ;;
  esac
  [[ -f "${STAGE}.partial/setup.py" ]] || die "staged source is missing setup.py"
  mv "${STAGE}.partial" "${STAGE}"
}


# 归档回归只加载函数，禁止在 source 时执行准备动作。
[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0

source "$SCRIPTS_DIR/prepare_runtime_tools.sh"
source "$SCRIPTS_DIR/runtime_env.sh"
bb_runtime_prepare_tools "${BIOBOX_PREFIX:-$PREFIX}" "$VENV"
readonly PREFIX VENV

[[ -f "${OVERRIDES}" ]] || die "override file missing: ${OVERRIDES}"
resolve_src
case "${SRC_MODE}" in copy|git) ;; *) die "invalid PXDESIGN_SRC_MODE: ${SRC_MODE} (expected copy or git)" ;; esac
[[ -f "${SRC}/setup.py" ]] || die "PXDesign setup.py missing under ${SRC}"

DATA="${PXDESIGN_DATA:-${PREFIX}}"
if [[ -n "${WEIGHTS_REUSE_FROM:-}" ]]; then die "WEIGHTS_REUSE_FROM is retired for managed preparation; configure existing paths or a directory symlink (no copy)"; fi

if [[ "${SKIP_WEIGHTS:-0}" != 1 ]]; then
  bb_runtime_prepare_resources "${ROOT}/../../bioBox" pxdesign.preview "${BIOBOX_PREFIX:-}" "${PXDESIGN_ENV_FILE:-}"
fi
ENV_FILE="${PXDESIGN_ENV_FILE:-${PREFIX}/conf/pxdesign.env}"
if [[ -f "${ENV_FILE}" ]]; then
  bb_runtime_load_env "$ENV_FILE" PXDESIGN_DATA CUDA_HOME LAYERNORM_TYPE CUDA_VISIBLE_DEVICES
  DATA="${PXDESIGN_DATA:-${DATA}}"
  if [[ "${DATA}" != /* ]]; then DATA="$(cd "$(dirname "${ENV_FILE}")/.." && pwd)/${DATA}"; fi
fi

mkdir -p "${PREFIX}"/{logs,conf,src} "${DATA}"/{release_data/checkpoint,tool_weights,protenix_data}
resolve_src_sha
echo "${TAG} src_sha=${SRC_SHA:0:12} protenix=${PINNED_PROTENIX_REF} pxdbench=${PXDBENCH_REF}"

if [[ -x "${VENV}/bin/python" ]]; then
  v="$("${VENV}/bin/python" -c 'import sys;print("%d.%d"%sys.version_info[:2])')"
  if [[ "${v}" != "3.14" ]]; then
    mv "${VENV}" "${VENV}.py${v/./}.bak.$(date +%Y%m%d%H%M%S)"
    echo "${TAG} moved old python ${v} venv aside"
  fi
fi
if [[ ! -x "$VENV/bin/python" ]]; then
  bb_runtime_run_step "$TAG" "$LOG_DIR" venv "$UV_BIN" venv --python "$BB_RUNTIME_PYTHON" --seed "$VENV"
  bb_host_check_venv "${BIOBOX_PREFIX:-$PREFIX}" "$VENV"
fi
export VIRTUAL_ENV="${VENV}"

bb_runtime_run_step "$TAG" "$LOG_DIR" torch "${UV_BIN}" pip install --python "${VENV}/bin/python" \
  --index-url "${PYPI_INDEX_URL}" --extra-index-url "${TORCH_INDEX_URL}" --index-strategy unsafe-best-match \
  "torch==2.14.1+cu130"
bb_runtime_run_step "$TAG" "$LOG_DIR" build_tools "${UV_BIN}" pip install --python "${VENV}/bin/python" --index-url "${PYPI_INDEX_URL}" \
  setuptools wheel ninja packaging cython "numpy>=2.0,<2.5"

STAGE="${PREFIX}/src/pxdesign-${SRC_SHA:0:12}"
stage_upstream_src

if [[ -f "${ROOT}/bb_suites/pxdesign/patches/pxdesign-argparse-percent.patch" ]]; then
  STAGE_PATCH="${ROOT}/bb_suites/pxdesign/patches/pxdesign-argparse-percent.patch"
else
  STAGE_PATCH="${ROOT}/patches/pxdesign-argparse-percent.patch"
fi
[[ -f "${STAGE_PATCH}" ]] || die "patch missing: ${STAGE_PATCH}"
if patch -p1 -d "${STAGE}" -R -s -f --dry-run -i "${STAGE_PATCH}" >/dev/null 2>&1; then
  echo "${TAG} pxdesign stage patch already applied"
else
  patch -p1 -d "${STAGE}" -N -f -i "${STAGE_PATCH}" || die "apply ${STAGE_PATCH} failed"
fi

REQS=(
  -r "${STAGE}/requirements.txt"
  "protenix @ git+https://github.com/bytedance/Protenix.git@${PINNED_PROTENIX_REF}"
  "pxdbench @ git+https://github.com/bytedance/PXDesignBench.git@${PXDBENCH_REF}"
  "colabdesign @ git+https://github.com/sokrypton/ColabDesign.git@${COLABDESIGN_REF}"
  "jax[cuda13]"
  einops natsort dm-tree posix_ipc
  -e "${STAGE}"
)
bb_runtime_run_step "$TAG" "$LOG_DIR" deps env DS_BUILD_OPS=0 "${UV_BIN}" pip install --python "${VENV}/bin/python" \
  --override "${OVERRIDES}" \
  --index-url "${PYPI_INDEX_URL}" --extra-index-url "${TORCH_INDEX_URL}" --index-strategy unsafe-best-match \
  --no-build-isolation-package deepspeed \
  "${REQS[@]}"

if [[ -f "${ROOT}/bb_suites/pxdesign/patches/pxdbench-json-float.patch" ]]; then
  PATCH_FILE="${ROOT}/bb_suites/pxdesign/patches/pxdbench-json-float.patch"
else
  PATCH_FILE="${ROOT}/patches/pxdbench-json-float.patch"
fi
[[ -f "${PATCH_FILE}" ]] || die "patch missing: ${PATCH_FILE}"
SITE_PKGS="$("${VENV}/bin/python" -c 'import sysconfig;print(sysconfig.get_paths()["purelib"])')"
if patch -p1 -d "${SITE_PKGS}" -R -s -f --dry-run -i "${PATCH_FILE}" >/dev/null 2>&1; then
  echo "${TAG} pxdbench patch already applied"
else
  bb_runtime_run_step "$TAG" "$LOG_DIR" patch_pxdbench patch -p1 -d "${SITE_PKGS}" -N -f -i "${PATCH_FILE}"
fi

export PATH="${VENV}/bin:${CUDA_HOME}/bin:${PATH}"
export LAYERNORM_TYPE="${LAYERNORM_TYPE:-torch}"
bb_runtime_run_step "$TAG" "$LOG_DIR" verify_import "${VENV}/bin/python" -c '
import torch, jax, jax.numpy as jnp, colabdesign, protenix, pxdbench, pxdesign
assert torch.cuda.is_available(), "torch.cuda.is_available() is False"
print("torch", torch.__version__, torch.version.cuda, torch.cuda.get_device_name(0))
print("jax", jax.__version__, jax.devices())
assert any(d.platform == "gpu" for d in jax.devices()), "jax sees no GPU"
print("jax matmul", float((jnp.ones((256,256)) @ jnp.ones((256,256))).sum()))
'
cat "${LOG_DIR}/install_verify_import.log"
[[ -x "${VENV}/bin/pxdesign" ]] || die "pxdesign console_script missing"
bb_runtime_run_step "$TAG" "$LOG_DIR" verify_cli "${VENV}/bin/pxdesign" pipeline --help
"${UV_BIN}" pip freeze --python "${VENV}/bin/python" > "${PREFIX}/conf/pip-freeze.txt"


if [[ "${SKIP_WEIGHTS:-0}" == 1 ]]; then echo "${TAG} status=environment_only src_sha=${SRC_SHA}"; else echo "${TAG} status=ok resources_verified=1 src_sha=${SRC_SHA}"; fi
