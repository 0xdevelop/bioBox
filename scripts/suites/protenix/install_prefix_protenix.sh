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

PY_REQ="${PROTENIX_PYTHON:-3.14}"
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
TAG="[install_prefix_protenix]"
RESOURCE_NOT_READY_RC=10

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

run_step() {
  local step="$1"; shift
  local log="${LOG_DIR}/install_${step}.log"
  echo "${TAG} step=${step}: $*"
  local rc=0
  "$@" >"${log}" 2>&1 || rc=$?
  if [[ ${rc} -ne 0 ]]; then
    echo "${TAG} FAIL step=${step} rc=${rc} log=${log}" >&2
    grep -E "Failed to (build|download|prepare)|No solution found|Because |error:|Error" "${log}" | head -20 >&2 || true
    echo "${TAG} ---- last 40 lines of ${log} ----" >&2
    tail -n 40 "${log}" >&2
    exit 1
  fi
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


HOST_ENV_SH="${SCRIPTS_DIR}/check_host_env.sh"
if [[ ! -f "${HOST_ENV_SH}" ]]; then
  die "missing host-env check script: ${HOST_ENV_SH}"
fi
# Same shared check used by install_bioBox.sh. System-level gaps only print
# official instructions and fail; uv / Python 3.14 are installed into PREFIX.
export HOST_ENV_PREFIX="${PREFIX}"
export CUDA_HOME
bash "${HOST_ENV_SH}" install
UV_BIN="${UV:-}"
if [[ -z "${UV_BIN}" ]]; then
  if [[ -x "${PREFIX}/runtime/uv/bin/uv" ]]; then UV_BIN="${PREFIX}/runtime/uv/bin/uv"
  elif [[ -x "${PREFIX}/runtime/uv/uv" ]]; then UV_BIN="${PREFIX}/runtime/uv/uv"
  elif command -v uv >/dev/null 2>&1; then UV_BIN="$(command -v uv)"
  elif [[ -x "${HOME}/.local/bin/uv" ]]; then UV_BIN="${HOME}/.local/bin/uv"
  else die "uv not found after host-env check"; fi
fi
export UV_PYTHON_INSTALL_DIR="${UV_PYTHON_INSTALL_DIR:-${PREFIX}/runtime/uv/python}"
export UV_CACHE_DIR="${UV_CACHE_DIR:-${PREFIX}/runtime/uv/cache}"

[[ -f "${OVERRIDES}" ]] || die "override file missing: ${OVERRIDES}"
resolve_src
case "${SRC_MODE}" in copy|git) ;; *) die "invalid PROTENIX_SRC_MODE: ${SRC_MODE} (expected copy or git)" ;; esac
[[ -f "${SRC}/setup.py" ]] || die "Protenix setup.py missing under ${SRC}"

mkdir -p "${PREFIX}"/{logs,conf,src}
resolve_src_sha
echo "${TAG} prefix=${PREFIX}"
echo "${TAG} src=${SRC} @ ${SRC_SHA}"
echo "${TAG} uv=${UV_BIN} ($("${UV_BIN}" --version))"
echo "${TAG} cuda=$("${CUDA_HOME}/bin/nvcc" --version | grep -o 'release [0-9.]*')  torch_index=${TORCH_INDEX_URL} pypi_index=${PYPI_INDEX_URL}"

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
if [[ -z "${PROTENIX_MODEL:-}" ]]; then
  PROTENIX_MODEL="$(sed -n 's/^PROTENIX_MODEL=//p' "${ENV_FILE}" | tail -n1 | tr -d '"')"
fi
PROTENIX_MODEL="${PROTENIX_MODEL:-protenix_base_default_v1.0.0}"
DATA_ROOT="$(sed -n 's/^PROTENIX_ROOT_DIR=//p' "${ENV_FILE}" | tail -n1 | tr -d '"')"
DATA_ROOT="${DATA_ROOT:-${PREFIX}/data}"
if [[ "${DATA_ROOT}" != /* ]]; then DATA_ROOT="$(cd "$(dirname "${ENV_FILE}")/.." && pwd)/${DATA_ROOT}"; fi
CKPT="${DATA_ROOT}/checkpoint/${PROTENIX_MODEL}.pt"
echo "${TAG} PROTENIX_MODEL=${PROTENIX_MODEL} PROTENIX_ROOT_DIR=${DATA_ROOT}"

# The product binary is the only weight transport/lock owner. No curl fallback.
if [[ -n "${WEIGHTS_REUSE_FROM:-}" ]]; then die "WEIGHTS_REUSE_FROM is retired for managed preparation; configure existing paths or a directory symlink (no copy)"; fi

resource_state_from_json() {
  local f="$1"
  [[ -s "${f}" ]] || return 0
  sed -n 's/.*"state":"\([^"]*\)".*/\1/p' "${f}" | head -n1
}

resources_not_ready_exit() {
  local set_id="$1" state="$2" native="$3"
  local root="${BIOBOX_PREFIX:-<product-prefix>}"
  local env_file="${ENV_FILE:-}"
  if [[ -z "${env_file}" ]]; then
    case "${set_id}" in
      protenix.*) env_file="${PROTENIX_ENV_FILE:-}" ;;
      pxdesign.*) env_file="${PXDESIGN_ENV_FILE:-}" ;;
    esac
  fi
  echo "${TAG} resources not ready: ${set_id} state=${state}"
  echo "${TAG} 推理资源未就绪，不能当作可推理；此步可原样重跑，不启动 Python CLI。"
  echo "${TAG} 接续："
  echo "${TAG}   ${native} resource --root ${root} --env-file ${env_file:-<substituted-env>} status ${set_id}"
  echo "${TAG}   ${native} resource --root ${root} --env-file ${env_file:-<substituted-env>} prepare ${set_id} --confirm <status token>"
  echo "${TAG} 或将已 pin 的文件放到 status 列出的路径。默认关闭自动下载，不要把 DownloadEnabled 打开当成本步成功。"
  exit "${RESOURCE_NOT_READY_RC}"
}

prepare_managed_resources() {
  local set_id="$1"
  local native="${ROOT}/../../bioBox"
  [[ -x "${native}" ]] || die "integrated native resource coordinator missing; no weight download attempted"
  local args=(resource)
  if [[ -n "${BIOBOX_PREFIX:-}" ]]; then
    args+=(--root "${BIOBOX_PREFIX}")
  fi
  local env_file="${ENV_FILE:-}"
  if [[ -z "${env_file}" ]]; then
    case "${set_id}" in
      protenix.*) env_file="${PROTENIX_ENV_FILE:-}" ;;
      pxdesign.*) env_file="${PXDESIGN_ENV_FILE:-}" ;;
    esac
  fi
  if [[ -n "${env_file}" && -f "${env_file}" ]]; then
    args+=(--env-file "${env_file}")
  fi
  mkdir -p "${LOG_DIR}"
  local status_rc=0
  "${native}" "${args[@]}" status "${set_id}" > "${LOG_DIR}/resource_status.json" 2> "${LOG_DIR}/resource_status.err" || status_rc=$?
  if [[ -s "${LOG_DIR}/resource_status.err" ]]; then
    cat "${LOG_DIR}/resource_status.err" >&2
  fi
  if [[ -s "${LOG_DIR}/resource_status.json" ]]; then
    cat "${LOG_DIR}/resource_status.json"
  fi
  if [[ ${status_rc} -eq 0 ]] && grep -q '"state":"ready"' "${LOG_DIR}/resource_status.json" 2>/dev/null; then
    echo "${TAG} resources already ready: ${set_id}"
    return 0
  fi
  local state
  state="$(resource_state_from_json "${LOG_DIR}/resource_status.json")"
  if [[ ${status_rc} -ne 0 ]]; then
    case "${state}" in
      download_disabled|misconfigured|awaiting_confirmation)
        resources_not_ready_exit "${set_id}" "${state}" "${native}"
        ;;
    esac
    die "resource check failed for ${set_id} (rc=${status_rc} state=${state:-unknown}); pin the printed files or pass a substituted --env-file / PROTENIX_ENV_FILE / PXDESIGN_ENV_FILE. no Python CLI started"
  fi
  local prepare_rc=0
  "${native}" "${args[@]}" prepare "${set_id}" > "${LOG_DIR}/resource_prepare.json" 2> "${LOG_DIR}/resource_prepare.err" || prepare_rc=$?
  if [[ -s "${LOG_DIR}/resource_prepare.err" ]]; then
    cat "${LOG_DIR}/resource_prepare.err" >&2
  fi
  if [[ -s "${LOG_DIR}/resource_prepare.json" ]]; then
    cat "${LOG_DIR}/resource_prepare.json"
  fi
  if [[ ${prepare_rc} -eq 0 ]]; then
    return 0
  fi
  state="$(resource_state_from_json "${LOG_DIR}/resource_prepare.json")"
  [[ -n "${state}" ]] || state="$(resource_state_from_json "${LOG_DIR}/resource_status.json")"
  case "${state}" in
    download_disabled|misconfigured|awaiting_confirmation)
      resources_not_ready_exit "${set_id}" "${state}" "${native}"
      ;;
  esac
  die "resources not ready for ${set_id} (rc=${prepare_rc} state=${state:-unknown}); place already-pinned files at the printed paths, or enable download in conf/config.yaml and rerun with --confirm. this step is rerunnable. no Python CLI started"
}

if [[ "${SKIP_WEIGHTS:-0}" != 1 ]]; then
  prepare_managed_resources protenix.v1
fi

READY_MARK="${PREFIX}/conf/install.ready"
STAGE="${PREFIX}/src/protenix-${SRC_SHA:0:12}"
if [[ "${SKIP_WEIGHTS:-0}" != "1" && "${RECREATE_VENV:-0}" != "1" && -x "${VENV}/bin/protenix" && -x "${VENV}/bin/python" && -s "${CKPT}" && -f "${STAGE}/setup.py" ]]; then
  PYV="$("${VENV}/bin/python" -c 'import sys;print("%d.%d.%d"%sys.version_info[:3])')"
  if [[ "${PYV}" == 3.14.* ]]; then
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
  run_step venv "${UV_BIN}" venv --python "${PY_REQ}" --seed "${VENV}"
fi
PYV="$("${VENV}/bin/python" -c 'import sys;print("%d.%d.%d"%sys.version_info[:3])')"
[[ "${PYV}" == 3.14.* ]] || die "venv python is ${PYV}, hard constraint requires 3.14 (RECREATE_VENV=1 to rebuild)"
echo "${TAG} venv=${VENV} python=${PYV}"
export VIRTUAL_ENV="${VENV}"

run_step torch "${UV_BIN}" pip install --python "${VENV}/bin/python" \
  --index-url "${PYPI_INDEX_URL}" --extra-index-url "${TORCH_INDEX_URL}" --index-strategy unsafe-best-match \
  "${TORCH_SPEC[@]}"

run_step build_tools "${UV_BIN}" pip install --python "${VENV}/bin/python" --index-url "${PYPI_INDEX_URL}" \
  setuptools wheel ninja packaging cython "numpy>=2.4.1,<2.5"

stage_upstream_src

NBI_ARGS=()
for p in "${NO_BUILD_ISOLATION_PKGS[@]}"; do NBI_ARGS+=(--no-build-isolation-package "${p}"); done
run_step protenix env DS_BUILD_OPS=0 "${UV_BIN}" pip install --python "${VENV}/bin/python" \
  --override "${OVERRIDES}" \
  --index-url "${PYPI_INDEX_URL}" --extra-index-url "${TORCH_INDEX_URL}" --index-strategy unsafe-best-match \
  "${NBI_ARGS[@]}" \
  "${STAGE}" "${EXTRA_REQS[@]}"

[[ -x "${VENV}/bin/protenix" ]] || die "protenix console_script missing after install"
export PATH="${VENV}/bin:${CUDA_HOME}/bin:${PATH}"
export LAYERNORM_TYPE="${LAYERNORM_TYPE:-torch}"
echo "${TAG} LAYERNORM_TYPE=${LAYERNORM_TYPE}"
run_step verify_import "${VENV}/bin/python" -c '
import torch, protenix, runner.batch_inference, cuequivariance_torch, cuequivariance_ops_torch, biotite, rdkit, gemmi
assert torch.version.cuda and torch.version.cuda.startswith("13"), torch.version.cuda
assert torch.cuda.is_available(), "torch.cuda.is_available() is False"
x = torch.randn(1024, 1024, device="cuda"); y = (x @ x).sum().item()
print("torch", torch.__version__, "cuda", torch.version.cuda, "device", torch.cuda.get_device_name(0), "cap", torch.cuda.get_device_capability(0))
print("biotite", biotite.__version__, "rdkit", rdkit.__version__, "cuequivariance_ops_torch ok")
'
cat "${LOG_DIR}/install_verify_import.log"
run_step verify_cli "${VENV}/bin/protenix" --help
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
