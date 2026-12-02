#!/bin/bash
# 只构建，不 bump 版本、不打 tag、不 push、不装系统服务。
# Linux 发行打包阶段。总入口是根目录 ./build.sh pack。
#   ./build.sh pack [release|test|debug] [linux_amd64|linux_arm64|both|*.yaml]
# 发布包（每个 arch）：
#   独立单产品包 protenix_/pxdesign_linux_<arch>_<mode>_<version>.zip：install_<app>.sh，默认 ~/.local/share/<app>
#   整合包 bioBox_linux_<arch>_<mode>_<version>.zip：普通用户跑 install_bioBox.sh，
#   默认装到该普通用户家目录下的 .bioBox；开机未登录自启需一次明确授权 enable-linger，授权一次后断电再开机也能自启。
#   独立 SDK 包 bioBox_sdk_{server,client}_linux_<arch>_<mode>_<version>.zip：.a/.h，不含在整合包内。
# 幂等：已就绪步骤跳过（FORCE_*=1 强制重做）。
# PREFIX_ROOT：把双 prefix 装到 <PREFIX_ROOT>/{protenix,pxdesign}（默认 <repo>/bb_prefix）。
set -euo pipefail

project_path=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "${project_path}"

TAG="[build]"
CANONICAL_PREFIX_ROOT="${project_path}/bb_prefix"
PREFIX_ROOT="${PREFIX_ROOT:-${CANONICAL_PREFIX_ROOT}}"
PROTENIX_PREFIX="${PROTENIX_PREFIX:-${PREFIX_ROOT}/protenix}"
PXDESIGN_PREFIX="${PXDESIGN_PREFIX:-${PREFIX_ROOT}/pxdesign}"
export PREFIX_ROOT PROTENIX_PREFIX PXDESIGN_PREFIX

usage() {
  cat <<'EOF'
Usage:
  ./build.sh pack [release|test|debug] [linux_amd64|linux_arm64|both|*.yaml]

Packs Linux release zips into build/upload_tmp_dir/：
            <app>_linux_<arch>_<mode>_<version>.zip（独立单产品包，protenix / pxdesign）
            bioBox_linux_<arch>_<mode>_<version>.zip（整合包：服务二进制 + install 脚本 +
            用户级 systemd 单元模板 + example_test + runtime/{protenix,pxdesign} +
            UPDATE_LIST.txt / UPDATE_NOTES.txt；不含 conf/config.yaml，首次启动由程序生成，
            也不含 SDK）
            bioBox_sdk_{server,client}_linux_<arch>_<mode>_<version>.zip（独立 SDK 包：
            .a / .h，与服务整合包路径和依赖分开，拷走不影响 API 程序）
Idempotency:
  已就绪则跳过。强制重做：FORCE_PROTENIX=1 / FORCE_PXDESIGN=1 / FORCE_PACK=1
  或 RECREATE_VENV=1 传给 protenix 安装脚本。

Prefix:
  PREFIX_ROOT=<dir>     安装到 <dir>/{protenix,pxdesign}（默认 <repo>/bb_prefix）

Notes:
  - 不做发布（发版走根目录 git_tag.sh / Actions）
  - 不合并两个 prefix venv；不用 Docker / conda / Python 3.11
  - 版本号来自 bb_build/gen_pre_build_config_*.yaml（由 scripts/gen_pre_build_config.sh 生成）
  - BUILD_INFO：工作区相对 HEAD dirty 时 commit 带 -dirty 后缀，并写 dirty=1
  - 交付 zip 前应先提交再 FORCE_PACK=1 打包，使 BUILD_INFO.commit == HEAD
  - 服务二进制用 cgo（SQLite）：目标 arch 与本机不同时需交叉编译器，
    默认 x86_64-linux-gnu-gcc / aarch64-linux-gnu-gcc，可用 CC_linux_amd64 / CC_linux_arm64 指定
  - 前端与 test_ui 由根目录 gen_frontend.sh、gen_test_ui.sh 现场构建（需 bun）
EOF
}

ensure_go() {
  if command -v go >/dev/null 2>&1; then
    return 0
  fi
  if [[ -x "${HOME}/.local/go/bin/go" ]]; then
    export PATH="${HOME}/.local/go/bin:${PATH}"
    return 0
  fi
  echo "${TAG} go not found in PATH (expected host Go or ~/.local/go/bin/go)" >&2
  exit 1
}

ensure_zip() {
  if ! command -v zip >/dev/null 2>&1; then
    echo "${TAG} zip not found in PATH" >&2
    exit 1
  fi
}

# --- arg parse ---
TARGET="pack"
RUN_MODE_ARG="release"
ARCH_ARGS=()

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  usage
  exit 0
fi

if [[ $# -gt 0 ]]; then
  case "$1" in
    pack)
      shift
      ;;
    release|test|debug)
      # ./build.sh release linux_arm64（release.yml 旧位置用法）→ 等同 pack
      TARGET="pack"
      RUN_MODE_ARG="$1"
      shift
      ;;
    linux_amd64|linux_arm64|both|*.yaml|*.yml)
      TARGET="pack"
      ;;
    *)
      echo "${TAG} unknown arg: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    release|test|debug)
      RUN_MODE_ARG="$1"
      ;;
    linux_amd64|linux_arm64|both|*.yaml|*.yml)
      ARCH_ARGS+=("$1")
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "${TAG} unknown arg: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

case "${RUN_MODE_ARG}" in
  release|test|debug) ;;
  *)
    echo "${TAG} invalid run mode: ${RUN_MODE_ARG}" >&2
    exit 2
    ;;
esac

ensure_go
mkdir -p tmp

resolve_config() {
  local arg="$1"
  case "${arg}" in
    linux_amd64) echo "bb_build/gen_pre_build_config_linux_amd64.yaml" ;;
    linux_arm64) echo "bb_build/gen_pre_build_config_linux_arm64.yaml" ;;
    both)
      echo "both"
      ;;
    *.yaml|*.yml)
      [[ -f "${arg}" ]] || { echo "${TAG} config not found: ${arg}" >&2; exit 1; }
      echo "${arg}"
      ;;
    *)
      echo "${TAG} unknown config selector: ${arg}" >&2
      exit 1
      ;;
  esac
}


# 解析要打包的 gen yaml 列表（pack / all 用）
GO_CONFIGS=()
if [[ ${#ARCH_ARGS[@]} -eq 0 ]]; then
  if [[ "${TARGET}" == "pack" || "${TARGET}" == "all" ]]; then
    # 默认双 arch
    GO_CONFIGS=("bb_build/gen_pre_build_config_linux_amd64.yaml" "bb_build/gen_pre_build_config_linux_arm64.yaml")
  fi
else
  for a in "${ARCH_ARGS[@]}"; do
    resolved="$(resolve_config "${a}")"
    if [[ "${resolved}" == "both" ]]; then
      GO_CONFIGS+=("bb_build/gen_pre_build_config_linux_amd64.yaml" "bb_build/gen_pre_build_config_linux_arm64.yaml")
    else
      GO_CONFIGS+=("${resolved}")
    fi
  done
fi

# 去重保序
if [[ ${#GO_CONFIGS[@]} -gt 0 ]]; then
  _dedup=()
  for c in "${GO_CONFIGS[@]}"; do
    _seen=0
    for d in "${_dedup[@]:-}"; do
      [[ "${d}" == "${c}" ]] && _seen=1 && break
    done
    [[ ${_seen} -eq 0 ]] && _dedup+=("${c}")
  done
  GO_CONFIGS=("${_dedup[@]}")
fi

load_export() {
  local config_file="$1"
  [[ -f "${config_file}" ]] || { echo "${TAG} missing ${config_file}; run ./scripts/gen_pre_build_config.sh all first" >&2; exit 1; }
  local export_file="tmp/build_export_${config_file##*/}.env"
  # yaml 导出也含 PREFIX_ROOT，不能冲掉用户指定的安装根
  local _keep_prefix_root="${PREFIX_ROOT}"
  local _keep_protenix_prefix="${PROTENIX_PREFIX}"
  local _keep_pxdesign_prefix="${PXDESIGN_PREFIX}"
  go run scripts/gen_pre_build_config.go -validate "${config_file}"
  go run scripts/gen_pre_build_config.go -export "${config_file}" > "${export_file}"
  # shellcheck disable=SC1090
  source "${export_file}"
  PREFIX_ROOT="${_keep_prefix_root}"
  PROTENIX_PREFIX="${_keep_protenix_prefix}"
  PXDESIGN_PREFIX="${_keep_pxdesign_prefix}"
  export PREFIX_ROOT PROTENIX_PREFIX PXDESIGN_PREFIX
}

# 独立单产品包：<BUILD_MODE_ROOT>/<subdir> → <app>_linux_<arch>_<mode>_<version>.zip
# （同一目录随后原样复制进整合包的 runtime/<subdir>）
pack_one_product() {
  local name="$1"
  local up
  up="$(echo "${name}" | tr 'a-z-' 'A-Z_')"
  local src_var="PRODUCT_${up}_SRC" sub_var="PRODUCT_${up}_BUILD_SUBDIR" env_var="PRODUCT_${up}_ENV"
  local wrap_var="PRODUCT_${up}_WRAPPER" inst_var="PRODUCT_${up}_INSTALL" pinst_var="PRODUCT_${up}_PREFIX_INSTALL"
  local policy_var="PRODUCT_${up}_ENV_POLICY" pinned_var="PRODUCT_${up}_PINNED_PROTENIX_REF" torch_var="PRODUCT_${up}_TORCH_HINT"
  local src="${!src_var}" subdir="${!sub_var}" envf="${!env_var}" wrapper="${!wrap_var}"
  local install_sh="${!inst_var}" prefix_install="${!pinst_var}"
  local policy="${!policy_var}" pinned_ref="${!pinned_var}" torch_hint="${!torch_var}"

  local out_dir="${BUILD_MODE_ROOT}/${subdir}"
  rm -rf "${out_dir}"
  mkdir -p "${out_dir}/bin" "${out_dir}/conf" "${out_dir}/scripts" "${out_dir}/deps" "${out_dir}/patches" "${out_dir}/src/${name}"

  [[ -d "${src}" ]] || { echo "${TAG} missing upstream src ${src}" >&2; exit 1; }
  git -C "${src}" rev-parse --verify HEAD >/dev/null 2>&1 \
    || { echo "${TAG} upstream src is not a git work tree: ${src}" >&2; exit 1; }
  local src_sha
  src_sha="$(git -C "${src}" rev-parse HEAD)"
  echo "${TAG} bundle upstream ${name} @ ${src_sha:0:12} via git archive"
  git -C "${src}" archive --format=tar HEAD | tar -x -C "${out_dir}/src/${name}"
  printf '%s\n' "${src_sha}" > "${out_dir}/src/SRC_SHA"
  [[ -f "${out_dir}/src/${name}/setup.py" ]] || { echo "${TAG} git archive missing setup.py for ${name}" >&2; exit 1; }

  cp -f "${project_path}/bb_suites/${name}/deps.txt" "${out_dir}/deps/${name}.txt"
  if [[ "${name}" == "pxdesign" ]]; then
    cp -f "${project_path}/bb_suites/pxdesign/patches/pxdesign-argparse-percent.patch" "${project_path}/bb_suites/pxdesign/patches/pxdbench-json-float.patch" \
      "${out_dir}/patches/"
  fi

  local readme="${project_path}/docs/bb_upstream/package_${name}.md"
  for f in "${envf}" "${wrapper}" "${install_sh}" "${prefix_install}" "${readme}" \
           "${project_path}/scripts/install_common.sh"; do
    [[ -f "${f}" ]] || { echo "${TAG} missing ${f}" >&2; exit 1; }
  done
  cp -f "${install_sh}" "${out_dir}/install_${name}.sh"
  cp -f "${wrapper}" "${out_dir}/bin/${name}-run"
  cp -f "${envf}" "${out_dir}/conf/${name}.env"
  cp -f "${prefix_install}" "${project_path}/scripts/install_common.sh" \
    "${project_path}/scripts/check_host_env.sh" \
    "${out_dir}/scripts/"
  cp -f "${readme}" "${out_dir}/README.md"
  chmod a+x "${out_dir}/install_${name}.sh" "${out_dir}/bin/${name}-run" "${out_dir}/scripts/"*.sh
  if [[ -d "${src}/examples" ]]; then
    cp -a "${src}/examples" "${out_dir}/examples"
  fi

  cat > "${out_dir}/BUILD_INFO.txt" <<PBINFO
product=${name}
project=${PROJECT_NAME}
version=${PROJECT_VERSION}
run_mode=${RUN_MODE}
goos=${GOOS_TARGET}
goarch=${GOARCH_TARGET}
src_sha=${src_sha}
env_policy=${policy}
pinned_protenix_ref=${pinned_ref}
torch_hint=${torch_hint}
commit=${commit_for_info}
commit_head=${commit_hash}
dirty=${commit_dirty}
build_time=${build_time}
PBINFO

  local zip_name="${name}_${GOOS_TARGET}_${GOARCH_TARGET}_${RUN_MODE}_${PROJECT_VERSION}.zip"
  local zip_path="${project_path}/${UPLOAD_TMP_DIR}/${zip_name}"
  rm -f "${zip_path}"
  ( cd "${BUILD_MODE_ROOT}" && zip -qr "${zip_path}" "${subdir}" )
  echo "${TAG} packed ${UPLOAD_TMP_DIR}/${zip_name} (src_sha=${src_sha:0:12})"
}

SERVICE_APP="bioBox"
SERVICE_SRC="${project_path}"
SERVICE_WEB_READY=0

# 前端与 test_ui 的 dist 不进仓，go:embed 需要现场构建（每次 build.sh 只构建一次）
ensure_service_web() {
  [[ "${SERVICE_WEB_READY}" == "1" ]] && return 0
  ( cd "${project_path}" && bash ./gen_test_ui.sh && bash ./gen_frontend.sh )
  SERVICE_WEB_READY=1
}

service_cc() {
  local host_os host_arch
  host_os="$(go env GOHOSTOS)"
  host_arch="$(go env GOHOSTARCH)"
  if [[ "${host_os}" == "${GOOS_TARGET}" && "${host_arch}" == "${GOARCH_TARGET}" ]]; then
    if [[ -n "${CC:-}" ]]; then
      echo "${CC}"
    elif [[ "${GOOS_TARGET}" == "linux" ]]; then
      echo "gcc"
    else
      echo "cc"
    fi
    return 0
  fi
  local var="CC_${GOOS_TARGET}_${GOARCH_TARGET}" cc
  case "${GOARCH_TARGET}" in
    amd64) cc="${!var:-x86_64-linux-gnu-gcc}" ;;
    arm64) cc="${!var:-aarch64-linux-gnu-gcc}" ;;
    *) echo "${TAG} no cross compiler mapping for ${GOARCH_TARGET}" >&2; exit 1 ;;
  esac
  command -v "${cc}" >/dev/null 2>&1 \
    || { echo "${TAG} cross compiler ${cc} not found for ${GOOS_TARGET}/${GOARCH_TARGET} (set ${var})" >&2; exit 1; }
  echo "${cc}"
}

# 与 protenix_service/build.sh 相同的 ldflags；这里按目标 arch 交叉编译（SQLite 需 cgo）
build_service_binary() {
  local out="$1" cc go_version commit_time
  ensure_service_web
  cc="$(service_cc)"
  go_version="$(go version | awk '{print $3}')"
  commit_time="$(date -u -d "$(git show -s --format=%ci HEAD)" '+%Y-%m-%d_%H:%M:%S')"
  local ld="-X main.mGitCommitHash=${commit_hash} -X main.mGitCommitTime=${commit_time} -X main.mGoVersion=${go_version} -X main.mPackageOS=Linux -X main.mPackageTime=${build_time} -X main.mRunMode=${RUN_MODE} -s -w"
  echo "${TAG} build ${SERVICE_APP} ${GOOS_TARGET}/${GOARCH_TARGET} CC=${cc}"
  ( cd "${SERVICE_SRC}" && CGO_ENABLED=1 GOOS="${GOOS_TARGET}" GOARCH="${GOARCH_TARGET}" CC="${cc}" \
      go build -o "${out}" -trimpath -ldflags "${ld}" . )
  chmod a+x "${out}"
}

# 一个 zip、一个 install 脚本：<bundle>/ 下为模板布局 + runtime/<app>
pack_service_bundle() {
  local bundle="${BUILD_MODE_ROOT}/${SERVICE_APP}"
  [[ "${bundle}" == /* ]] || bundle="${project_path}/${bundle}"
  rm -rf "${bundle}"
  mkdir -p "${bundle}/conf" "${bundle}/runtime"
  for f in "${SERVICE_SRC}/example_files/${SERVICE_APP}.service" \
           "${SERVICE_SRC}/example_files/install_${SERVICE_APP}.sh" \
           "${project_path}/scripts/check_host_env.sh"; do
    [[ -f "${f}" ]] || { echo "${TAG} missing ${f}" >&2; exit 1; }
  done
  [[ -d "${SERVICE_SRC}/example_test" ]] || { echo "${TAG} missing example_test" >&2; exit 1; }
  build_service_binary "${bundle}/${SERVICE_APP}"
  cp -f "${SERVICE_SRC}/example_files/${SERVICE_APP}.service" "${bundle}/"
  cp -f "${SERVICE_SRC}/example_files/install_${SERVICE_APP}.sh" "${bundle}/install_${SERVICE_APP}.sh"
  cp -f "${project_path}/scripts/check_host_env.sh" "${bundle}/check_host_env.sh"
  chmod a+x "${bundle}/install_${SERVICE_APP}.sh" "${bundle}/check_host_env.sh"
  rm -rf "${bundle}/example_test"
  cp -a "${SERVICE_SRC}/example_test" "${bundle}/example_test"
  mkdir -p "${bundle}/data" "${bundle}/conf"
  # 不把 config_example.yaml 打进包或装进 conf/config.yaml；首次启动由程序生成。
  # 运行时材料与独立单产品包同一份（pack_one_product 已生成）
  for product in ${PRODUCT_NAMES}; do
    local up sub_var subdir
    up="$(echo "${product}" | tr 'a-z-' 'A-Z_')"
    sub_var="PRODUCT_${up}_BUILD_SUBDIR"
    subdir="${!sub_var}"
    cp -a "${BUILD_MODE_ROOT}/${subdir}" "${bundle}/runtime/${subdir}"
  done
  cat > "${bundle}/BUILD_INFO.txt" <<SBINFO
product=${SERVICE_APP}
project=${PROJECT_NAME}
version=${PROJECT_VERSION}
run_mode=${RUN_MODE}
goos=${GOOS_TARGET}
goarch=${GOARCH_TARGET}
runtimes=${PRODUCT_NAMES}
install_dir=/${SERVICE_APP}
commit=${commit_for_info}
commit_head=${commit_hash}
dirty=${commit_dirty}
build_time=${build_time}
SBINFO
  bash "${project_path}/scripts/write_update_materials.sh" "${bundle}"
  local zip_name="${SERVICE_APP}_${GOOS_TARGET}_${GOARCH_TARGET}_${RUN_MODE}_${PROJECT_VERSION}.zip"
  local zip_path="${project_path}/${UPLOAD_TMP_DIR}/${zip_name}"
  rm -f "${zip_path}"
  ( cd "${BUILD_MODE_ROOT}" && zip -qr "${zip_path}" "${SERVICE_APP}" )
  echo "${TAG} packed ${UPLOAD_TMP_DIR}/${zip_name}"
}

# SDK 与 API 服务包分开构建、分开打包：产物在 bb_sdk_{server,client}/，不写入 bioBox/。
pack_sdk_libraries() {
  echo "${TAG} build SDK c-archives ${GOOS_TARGET}/${GOARCH_TARGET}"
  CC="$(service_cc)" GOOS_TARGET="${GOOS_TARGET}" GOARCH_TARGET="${GOARCH_TARGET}" \
    RUN_MODE="${RUN_MODE}" BUILD_MODE_ROOT="${BUILD_MODE_ROOT}" \
    commit_hash="${commit_hash}" commit_for_info="${commit_for_info}" commit_dirty="${commit_dirty}" \
    build_time="${build_time}" \
    bash "${project_path}/bb_binarys/build_bb_binarys.sh"
  local kind subdir zip_name zip_path
  for kind in server client; do
    subdir="bb_sdk_${kind}"
    zip_name="${SERVICE_APP}_sdk_${kind}_${GOOS_TARGET}_${GOARCH_TARGET}_${RUN_MODE}_${PROJECT_VERSION}.zip"
    zip_path="${project_path}/${UPLOAD_TMP_DIR}/${zip_name}"
    [[ -d "${BUILD_MODE_ROOT}/${subdir}" ]] || { echo "${TAG} missing ${subdir}" >&2; exit 1; }
    [[ -s "${BUILD_MODE_ROOT}/${subdir}/libbb_sdk_${kind}.a" ]] || { echo "${TAG} missing ${subdir} archive" >&2; exit 1; }
    [[ -s "${BUILD_MODE_ROOT}/${subdir}/libbb_sdk_${kind}.h" ]] || { echo "${TAG} missing ${subdir} header" >&2; exit 1; }
    rm -f "${zip_path}"
    ( cd "${BUILD_MODE_ROOT}" && zip -qr "${zip_path}" "${subdir}" )
    echo "${TAG} packed ${UPLOAD_TMP_DIR}/${zip_name}"
  done
}

pack_ready() {
  local mode="$1"
  [[ "${FORCE_PACK:-0}" == "1" ]] && return 1
  [[ "${commit_dirty}" == "1" ]] && return 1
  local zip_path="${UPLOAD_TMP_DIR}/${SERVICE_APP}_${GOOS_TARGET}_${GOARCH_TARGET}_${mode}_${PROJECT_VERSION}.zip"
  local s="${SERVICE_APP}" bi
  [[ -s "${zip_path}" ]] || return 1
  bi="$(unzip -p "${zip_path}" "${s}/BUILD_INFO.txt" 2>/dev/null || true)"
  echo "${bi}" | grep -qx "commit=${commit_hash}" || return 1
  echo "${bi}" | grep -qx "dirty=0" || return 1
  for f in "${s}/${s}" "${s}/${s}.service" "${s}/install_${s}.sh" "${s}/check_host_env.sh" \
           "${s}/example_test/README.md" "${s}/example_test/bbcall.sh" \
           "${s}/UPDATE_LIST.txt" "${s}/UPDATE_NOTES.txt"; do
    unzip -l "${zip_path}" "${f}" >/dev/null 2>&1 || return 1
  done
  for product in ${PRODUCT_NAMES}; do
    local up sub_var subdir
    up="$(echo "${product}" | tr 'a-z-' 'A-Z_')"
    sub_var="PRODUCT_${up}_BUILD_SUBDIR"
    subdir="${!sub_var}"
    unzip -l "${zip_path}" "${s}/runtime/${subdir}/install_${product}.sh" >/dev/null 2>&1 || return 1
    unzip -l "${zip_path}" "${s}/runtime/${subdir}/scripts/check_host_env.sh" >/dev/null 2>&1 || return 1
    unzip -l "${zip_path}" "${s}/runtime/${subdir}/src/${product}/setup.py" >/dev/null 2>&1 || return 1
    # 独立单产品包
    local pzip="${UPLOAD_TMP_DIR}/${product}_${GOOS_TARGET}_${GOARCH_TARGET}_${mode}_${PROJECT_VERSION}.zip" pbi
    [[ -s "${pzip}" ]] || return 1
    pbi="$(unzip -p "${pzip}" "${subdir}/BUILD_INFO.txt" 2>/dev/null || true)"
    echo "${pbi}" | grep -qx "commit=${commit_hash}" || return 1
    echo "${pbi}" | grep -qx "dirty=0" || return 1
    unzip -l "${pzip}" "${subdir}/scripts/check_host_env.sh" >/dev/null 2>&1 || return 1
    unzip -l "${pzip}" "${subdir}/install_${product}.sh" >/dev/null 2>&1 || return 1
    unzip -l "${pzip}" "${subdir}/src/${product}/setup.py" >/dev/null 2>&1 || return 1
  done
  local kind szk szi
  for kind in server client; do
    szk="${UPLOAD_TMP_DIR}/${SERVICE_APP}_sdk_${kind}_${GOOS_TARGET}_${GOARCH_TARGET}_${mode}_${PROJECT_VERSION}.zip"
    [[ -s "${szk}" ]] || return 1
    szi="$(unzip -p "${szk}" "bb_sdk_${kind}/BUILD_INFO.txt" 2>/dev/null || true)"
    echo "${szi}" | grep -qx "commit=${commit_hash}" || return 1
    echo "${szi}" | grep -qx "dirty=0" || return 1
    unzip -l "${szk}" "bb_sdk_${kind}/libbb_sdk_${kind}.a" >/dev/null 2>&1 || return 1
    unzip -l "${szk}" "bb_sdk_${kind}/libbb_sdk_${kind}.h" >/dev/null 2>&1 || return 1
  done
  return 0
}

build_pack_one() {
  local config_file="$1"
  load_export "${config_file}"
  local RUN_MODE="${RUN_MODE_ARG}"
  local BUILD_MODE_ROOT="${BUILD_ROOT}/${RUN_MODE}"
  mkdir -p "${BUILD_MODE_ROOT}" "${UPLOAD_TMP_DIR}"
  if pack_ready "${RUN_MODE}"; then
    echo "${TAG} skip pack ${GOOS_TARGET}/${GOARCH_TARGET} (ready: ${PROJECT_VERSION} @ ${commit_hash:0:12} dirty=0)"
    return 0
  fi
  echo "${TAG} project=${PROJECT_NAME} version=${PROJECT_VERSION} mode=${RUN_MODE} target=${GOOS_TARGET}/${GOARCH_TARGET}"
  echo "${TAG} commit=${commit_for_info} build_time=${build_time}"
  for product in ${PRODUCT_NAMES}; do
    pack_one_product "${product}"
  done
  pack_service_bundle
  pack_sdk_libraries
  if [[ "${commit_dirty}" == "1" ]]; then
    echo "${TAG} WARN: working tree dirty -> BUILD_INFO.commit=${commit_for_info}; commit then FORCE_PACK=1" >&2
  fi
}

build_pack() {
  ensure_zip
  [[ ${#GO_CONFIGS[@]} -gt 0 ]] || GO_CONFIGS=("bb_build/gen_pre_build_config_linux_amd64.yaml" "bb_build/gen_pre_build_config_linux_arm64.yaml")
  commit_hash="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
  build_time="$(date -u +'%Y-%m-%d_%H:%M:%S')"
  if [[ -n "$(git status --porcelain 2>/dev/null || true)" ]]; then
    commit_dirty=1
    commit_for_info="${commit_hash}-dirty"
  else
    commit_dirty=0
    commit_for_info="${commit_hash}"
  fi
  for cfg in "${GO_CONFIGS[@]}"; do
    build_pack_one "${cfg}"
  done
  ls -la build/upload_tmp_dir/*_"${RUN_MODE_ARG}"_*.zip
}

echo "${TAG} linux release pack mode=${RUN_MODE_ARG}"
build_pack
echo "${TAG} done linux release pack"
