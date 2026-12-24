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
  PREFIX="${PROTENIX_PREFIX:-${PREFIX_ROOT}/protenix}"
else
  PREFIX="${PROTENIX_PREFIX:-${ROOT}/bb_prefix/protenix}"
fi

if [[ -n "${PROTENIX_OVERRIDES:-}" ]]; then
  OVERRIDES="${PROTENIX_OVERRIDES}"
elif [[ -f "${ROOT}/bb_suites/protenix/deps.txt" ]]; then
  OVERRIDES="${ROOT}/bb_suites/protenix/deps.txt"
else
  OVERRIDES="${ROOT}/deps/protenix.txt"
fi
TORCH_INDEX_URL="${TORCH_INDEX_URL:-https://download.pytorch.org/whl/cu130}"
PYPI_INDEX_URL="${PYPI_INDEX_URL:-https://pypi.org/simple}"
export CUDA_HOME="${CUDA_HOME:-/usr/local/cuda-13.0}"
VENV="${PREFIX}/venv"
LOG_DIR="${PREFIX}/logs"
TAG="[prepare_runtime_protenix]"

TORCH_SPEC=(torch==2.14.1+cu130 torchvision==0.29.1+cu130)
EXTRA_REQS=(cuequivariance-ops-torch-cu13)
NO_BUILD_ISOLATION_PKGS=(deepspeed)

die() { echo "${TAG} FAIL: $*" >&2; exit 1; }

resolve_src() {
  if [[ -n "${PROTENIX_SRC:-}" ]]; then
    SRC="${PROTENIX_SRC}"
    SRC_MODE="${PROTENIX_SRC_MODE:-copy}"
    return 0
  fi
  if [[ -f "${ROOT}/src/SRC_SHA" && -f "${ROOT}/src/protenix/setup.py" ]]; then
    SRC="${ROOT}/src/protenix"
    SRC_MODE=copy
    SRC_SHA_FILE="${ROOT}/src/SRC_SHA"
    return 0
  fi
  if [[ -n "${REPO_PROTENIX_SRC:-}" && -f "${REPO_PROTENIX_SRC}/setup.py" ]]; then
    SRC="${REPO_PROTENIX_SRC}"
    SRC_MODE=git
    return 0
  fi
  die "no Protenix source (set PROTENIX_SRC, or use a release package with src/protenix)"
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
    *) die "invalid PROTENIX_SRC_MODE: ${SRC_MODE} (expected copy or git)" ;;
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
case "${SRC_MODE}" in copy|git) ;; *) die "invalid PROTENIX_SRC_MODE: ${SRC_MODE} (expected copy or git)" ;; esac
[[ -f "${SRC}/setup.py" ]] || die "Protenix setup.py missing under ${SRC}"

mkdir -p "${PREFIX}"/{logs,conf,src}
resolve_src_sha
echo "${TAG} src_sha=${SRC_SHA}"

ENV_FILE="${PROTENIX_ENV_FILE:-${PREFIX}/conf/protenix.env}"
if [[ ! -f "${ENV_FILE}" ]]; then
  if [[ -f "${ROOT}/bb_suites/protenix/protenix.env" ]]; then
    ENV_TMPL="${ROOT}/bb_suites/protenix/protenix.env"
  elif [[ -f "${ROOT}/conf/protenix.env" ]]; then
    ENV_TMPL="${ROOT}/conf/protenix.env"
  else
    die "env template missing (expected example_files/protenix.env or conf/protenix.env)"
  fi
  mkdir -p "$(dirname "${ENV_FILE}")"
  sed "s|@PREFIX@|${PREFIX}|g" "${ENV_TMPL}" > "${ENV_FILE}"
  echo "${TAG} wrote ${ENV_FILE}"
fi
BB_RUNTIME_MODEL_OVERRIDE="${PROTENIX_MODEL:-}"
unset PROTENIX_ROOT_DIR
bb_runtime_load_env "$ENV_FILE" PROTENIX_MODEL PROTENIX_ROOT_DIR
PROTENIX_MODEL="${BB_RUNTIME_MODEL_OVERRIDE:-${PROTENIX_MODEL:-protenix_base_default_v1.0.0}}"
DATA_ROOT="${PROTENIX_ROOT_DIR:-${PREFIX}/data}"
if [[ "${DATA_ROOT}" != /* ]]; then DATA_ROOT="$(cd "$(dirname "${ENV_FILE}")/.." && pwd)/${DATA_ROOT}"; fi
CKPT="${DATA_ROOT}/checkpoint/${PROTENIX_MODEL}.pt"
echo "${TAG} PROTENIX_MODEL=${PROTENIX_MODEL} PROTENIX_ROOT_DIR=${DATA_ROOT}"

# The product binary is the only weight transport/lock owner. No curl fallback.
if [[ -n "${WEIGHTS_REUSE_FROM:-}" ]]; then die "WEIGHTS_REUSE_FROM is retired for managed preparation; configure existing paths or a directory symlink (no copy)"; fi

if [[ "${SKIP_WEIGHTS:-0}" != 1 ]]; then
  bb_runtime_prepare_resources "${ROOT}/../../bioBox" protenix.v1 "${BIOBOX_PREFIX:-}" "${ENV_FILE}"
fi

READY_MARK="${PREFIX}/conf/install.ready"
STAGE="${PREFIX}/src/protenix-${SRC_SHA:0:12}"
if [[ "${SKIP_WEIGHTS:-0}" != "1" && "${RECREATE_VENV:-0}" != "1" && -x "${VENV}/bin/protenix" && -x "${VENV}/bin/python" && -s "${CKPT}" && -f "${STAGE}/setup.py" ]]; then
  PYV="$("${VENV}/bin/python" -c 'import sys;print("%d.%d.%d"%sys.version_info[:3])')"
  if [[ "${PYV}" == "$BB_HOST_PYTHON_PIN" ]]; then
    bb_host_check_venv "${BIOBOX_PREFIX:-$PREFIX}" "$VENV" "$BB_RUNTIME_PYTHON"
    {
      echo "src_sha=${SRC_SHA}"
      echo "model=${PROTENIX_MODEL}"
      echo "python=${PYV}"
    } > "${READY_MARK}"
    echo "${TAG} skip: already ready python=${PYV} src_sha=${SRC_SHA:0:12} model=${PROTENIX_MODEL}"
    echo "${TAG} status=ok src_sha=${SRC_SHA} model=${PROTENIX_MODEL} skipped=1"
    exit 0
  fi
fi

if [[ "${RECREATE_VENV:-0}" == "1" && -d "${VENV}" ]]; then
  rm -rf "${VENV}"
  rm -f "${READY_MARK}"
fi
if [[ ! -x "${VENV}/bin/python" ]]; then
  bb_runtime_run_step "$TAG" "$LOG_DIR" venv "$UV_BIN" venv --python "$BB_RUNTIME_PYTHON" --seed "$VENV"
fi
bb_host_check_venv "${BIOBOX_PREFIX:-$PREFIX}" "$VENV" "$BB_RUNTIME_PYTHON"
PYV="$("${VENV}/bin/python" -c 'import sys;print("%d.%d.%d"%sys.version_info[:3])')"
[[ "${PYV}" == "$BB_HOST_PYTHON_PIN" ]] || die "venv python is ${PYV}, expected $BB_HOST_PYTHON_PIN (RECREATE_VENV=1 to rebuild)"
echo "${TAG} python=${PYV}"
export VIRTUAL_ENV="${VENV}"

bb_runtime_run_step "$TAG" "$LOG_DIR" torch "${UV_BIN}" pip install --python "${VENV}/bin/python" \
  --index-url "${PYPI_INDEX_URL}" --extra-index-url "${TORCH_INDEX_URL}" --index-strategy unsafe-best-match \
  "${TORCH_SPEC[@]}"

bb_runtime_run_step "$TAG" "$LOG_DIR" build_tools "${UV_BIN}" pip install --python "${VENV}/bin/python" --index-url "${PYPI_INDEX_URL}" \
  setuptools wheel ninja packaging cython "numpy>=2.4.1,<2.5"

stage_upstream_src

NBI_ARGS=()
for p in "${NO_BUILD_ISOLATION_PKGS[@]}"; do NBI_ARGS+=(--no-build-isolation-package "${p}"); done
bb_runtime_run_step "$TAG" "$LOG_DIR" protenix env DS_BUILD_OPS=0 "${UV_BIN}" pip install --python "${VENV}/bin/python" \
  --override "${OVERRIDES}" \
  --index-url "${PYPI_INDEX_URL}" --extra-index-url "${TORCH_INDEX_URL}" --index-strategy unsafe-best-match \
  "${NBI_ARGS[@]}" \
  "${STAGE}" "${EXTRA_REQS[@]}"

[[ -x "${VENV}/bin/protenix" ]] || die "protenix console_script missing after install"
export PATH="${VENV}/bin:${CUDA_HOME}/bin:${PATH}"
export LAYERNORM_TYPE="${LAYERNORM_TYPE:-torch}"
echo "${TAG} LAYERNORM_TYPE=${LAYERNORM_TYPE}"
bb_runtime_run_step "$TAG" "$LOG_DIR" verify_import "${VENV}/bin/python" -c '
import torch, protenix, runner.batch_inference, cuequivariance_torch, cuequivariance_ops_torch, biotite, rdkit, gemmi
assert torch.version.cuda and torch.version.cuda.startswith("13"), torch.version.cuda
assert torch.cuda.is_available(), "torch.cuda.is_available() is False"
x = torch.randn(1024, 1024, device="cuda"); y = (x @ x).sum().item()
print("torch", torch.__version__, "cuda", torch.version.cuda, "device", torch.cuda.get_device_name(0), "cap", torch.cuda.get_device_capability(0))
print("biotite", biotite.__version__, "rdkit", rdkit.__version__, "cuequivariance_ops_torch ok")
'
cat "${LOG_DIR}/install_verify_import.log"
bb_runtime_run_step "$TAG" "$LOG_DIR" verify_cli "${VENV}/bin/protenix" --help
"${UV_BIN}" pip freeze --python "${VENV}/bin/python" > "${PREFIX}/conf/pip-freeze.txt"
echo "${TAG} freeze -> ${PREFIX}/conf/pip-freeze.txt"


# Preserve the existing completion-marker contract only for fully prepared resources.
if [[ "${SKIP_WEIGHTS:-0}" == 1 ]]; then
  echo "${TAG} status=environment_only src_sha=${SRC_SHA} model=${PROTENIX_MODEL}"
else
  {
    echo "src_sha=${SRC_SHA}"
    echo "model=${PROTENIX_MODEL}"
    echo "python=${PYV}"
  } > "${READY_MARK}"
  echo "${TAG} status=ok src_sha=${SRC_SHA} model=${PROTENIX_MODEL}"
fi
