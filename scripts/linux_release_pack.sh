#!/bin/bash

set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"
source scripts/repo_src_defaults.sh
source bb_build/build_common.sh

TAG="[build]"

bb_pack_usage() {
  cat <<'EOF'
Usage:
  ./build.sh pack [release|test|debug] [linux_amd64|linux_arm64|both|*.yaml]

Packs Linux release zips into build/upload_tmp_dir/：
            <app>_linux_<arch>_<mode>_<version>.zip（独立单产品包，protenix / pxdesign）
            bioBox_linux_<arch>_<mode>_<version>.zip（整合包：服务二进制 + install 脚本 +
            用户级 systemd 单元模板 + example_datas + runtime/{protenix,pxdesign} +
            UPDATE_LIST.txt / UPDATE_NOTES.txt；不含 conf/config.yaml，首次启动由程序生成，
            也不含 SDK）
            bioBox_sdk_{server,client}_linux_<arch>_<mode>_<version>.zip（独立 SDK 包：
            .a / .h，与服务整合包路径和依赖分开，拷走不影响 API 程序）
每次调用均重新组装 ZIP，不使用已有压缩包跳过构建。
Notes:
  - 不做发布（发版走根目录 git_tag.sh / Actions）
  - 只归档部署材料；不检查部署宿主，也不准备运行环境
  - 版本号来自 bb_build/gen_pre_build_config_*.yaml（由 scripts/gen_pre_build_config.sh 生成）
  - BUILD_INFO：工作区相对 HEAD dirty 时 commit 带 -dirty 后缀，并写 dirty=1
  - 交付 zip 前应先提交再打包，使 BUILD_INFO.commit == HEAD
  - 服务二进制用 cgo（SQLite）：目标 arch 与本机不同时需交叉编译器，
    默认 x86_64-linux-gnu-gcc / aarch64-linux-gnu-gcc，可用 CC_linux_amd64 / CC_linux_arm64 指定
  - 前端与 test_ui 由根目录 gen_frontend.sh、gen_test_ui.sh 现场构建（需 bun）
EOF
}

bb_pack_ensure_go() {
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

bb_pack_ensure_zip() {
  if ! command -v zip >/dev/null 2>&1; then
    echo "${TAG} zip not found in PATH" >&2
    exit 1
  fi
}

# 独立单产品包：<BUILD_MODE_ROOT>/<subdir> → <app>_linux_<arch>_<mode>_<version>.zip
# （同一目录随后原样复制进整合包的 runtime/<subdir>）
bb_pack_product() {
  local name="$1" up f
  up="$(echo "${name}" | tr 'a-z-' 'A-Z_')"
  local src_var="PRODUCT_${up}_SRC" sub_var="PRODUCT_${up}_BUILD_SUBDIR" env_var="PRODUCT_${up}_ENV"
  local wrap_var="PRODUCT_${up}_WRAPPER" inst_var="PRODUCT_${up}_INSTALL" prep_var="PRODUCT_${up}_RUNTIME_PREPARE"
  local policy_var="PRODUCT_${up}_ENV_POLICY" pinned_var="PRODUCT_${up}_PINNED_PROTENIX_REF" torch_var="PRODUCT_${up}_TORCH_HINT"
  local ref_var="PRODUCT_${up}_SOURCE_REF" lock_var="PRODUCT_${up}_LOCK_SHA256" src_sha
  local src="${!src_var}" subdir="${!sub_var}" envf="${!env_var}" wrapper="${!wrap_var}"
  local install_sh="${!inst_var}" runtime_prepare="${!prep_var}"
  local policy="${!policy_var}" pinned_ref="${!pinned_var}" torch_hint="${!torch_var}"

  src_sha=$(bb_source_gitlink "$BB_BUILD_HEAD" "$src")
  bb_source_check_checkout "$src" "$src_sha"
  local out_dir="${BUILD_MODE_ROOT}/${subdir}"
  rm -rf "${out_dir}"
  mkdir -p "${out_dir}/bin" "${out_dir}/conf" "${out_dir}/scripts" "${out_dir}/deps" "${out_dir}/patches" "${out_dir}/src/${name}"

  echo "${TAG} bundle upstream ${name} @ ${src_sha:0:12} via git archive"
  git -C "${src}" archive --format=tar "$src_sha" | tar -x -C "${out_dir}/src/${name}"
  printf '%s\n' "${src_sha}" > "${out_dir}/src/SRC_SHA"
  [[ -f "${out_dir}/src/${name}/setup.py" ]] || { echo "${TAG} git archive missing setup.py for ${name}" >&2; exit 1; }

  cp -f "${ROOT}/bb_suites/${name}/locks/linux_${GOARCH_TARGET}.txt" "${out_dir}/deps/${name}.txt"
  printf '%s  %s\n' "${!lock_var}" "${out_dir}/deps/${name}.txt" | sha256sum -c - >/dev/null || return 1
  local patches_var="PRODUCT_${up}_PATCHES" patch
  for patch in ${!patches_var}; do
    cp -f "${ROOT}/bb_suites/${name}/patches/${patch}" "${out_dir}/patches/"
  done

  local readme="${ROOT}/docs/bb_upstream/package_${name}.md"
  for f in "${envf}" "${wrapper}" "${install_sh}" "${runtime_prepare}" "${readme}" \
           "${ROOT}/scripts/install_common.sh"; do
    [[ -f "${f}" ]] || { echo "${TAG} missing ${f}" >&2; exit 1; }
  done
  cp -f "${install_sh}" "${out_dir}/install_${name}.sh"
  cp -f "${wrapper}" "${out_dir}/bin/${name}-run"
  cp -f "${envf}" "${out_dir}/conf/${name}.env"
  cp -f "${runtime_prepare}" "${ROOT}/scripts/install_common.sh" "${ROOT}/scripts/runtime_env.sh" \
    "${ROOT}/scripts/check_host_env.sh" "${ROOT}/scripts/prepare_runtime_tools.sh" \
    "${out_dir}/scripts/"
  cp -f "${readme}" "${out_dir}/README.md"
  chmod a+x "${out_dir}/install_${name}.sh" "${out_dir}/bin/${name}-run" "${out_dir}/scripts/"*.sh
  if [[ -d "${out_dir}/src/${name}/examples" ]]; then
    # 交付和安装均使用套件顶层 examples，压缩包内只存一份完整示例树。
    mv "${out_dir}/src/${name}/examples" "${out_dir}/examples"
  fi

  cat > "${out_dir}/BUILD_INFO.txt" <<PBINFO
product=${name}
project=${PROJECT_NAME}
version=${PROJECT_VERSION}
run_mode=${RUN_MODE}
goos=${GOOS_TARGET}
goarch=${GOARCH_TARGET}
uv_version=${BB_HOST_UV_PIN}
python_version=${BB_HOST_PYTHON_PIN}
dependency_lock_sha256=${!lock_var}
source_ref=${!ref_var}
src_sha=${src_sha}
env_policy=${policy}
pinned_protenix_ref=${pinned_ref}
torch_hint=${torch_hint}
commit=${BB_BUILD_COMMIT}
commit_head=${BB_BUILD_HEAD}
dirty=${BB_BUILD_DIRTY}
build_time=${BB_BUILD_TIME}
PBINFO

  local zip_name="${name}_${GOOS_TARGET}_${GOARCH_TARGET}_${RUN_MODE}_${PROJECT_VERSION}.zip"
  local zip_path="${ROOT}/${UPLOAD_TMP_DIR}/${zip_name}"
  rm -f "${zip_path}"
  ( cd "${BUILD_MODE_ROOT}" && zip -qr "${zip_path}" "${subdir}" )
  echo "${TAG} packed ${UPLOAD_TMP_DIR}/${zip_name} (src_sha=${src_sha:0:12})"
}

bb_pack_build_service() {
  local out="$1" cc go_version
  cc="$(bb_build_linux_cc "$GOARCH_TARGET")"
  go_version="$(go version | awk '{print $3}')"
  local ld="-X main.mGitCommitHash=${BB_BUILD_HEAD} -X main.mGitCommitTime=${BB_BUILD_COMMIT_TIME} -X main.mGoVersion=${go_version} -X main.mPackageOS=Linux -X main.mPackageTime=${BB_BUILD_TIME} -X main.mRunMode=${RUN_MODE} -s -w"
  echo "${TAG} build ${BB_BUILD_NAME} ${GOOS_TARGET}/${GOARCH_TARGET} CC=${cc}"
  ( cd "${ROOT}" && CGO_ENABLED=1 GOOS="${GOOS_TARGET}" GOARCH="${GOARCH_TARGET}" CC="${cc}" \
      go build -o "${out}" -trimpath -ldflags "${ld}" . )
  chmod a+x "${out}"
}

# 一个 zip、一个 install 脚本：<bundle>/ 下为模板布局 + runtime/<app>
bb_pack_service() {
  local bundle="${BUILD_MODE_ROOT}/${BB_BUILD_NAME}"
  [[ "${bundle}" == /* ]] || bundle="${ROOT}/${bundle}"
  rm -rf "${bundle}"
  mkdir -p "${bundle}/conf" "${bundle}/runtime"
  local f product up sub_var subdir set_var
  for f in "${ROOT}/example_files/${BB_BUILD_NAME}.service" \
           "${ROOT}/example_files/install_${BB_BUILD_NAME}.sh" \
           "${ROOT}/scripts/check_host_env.sh" "${ROOT}/scripts/prepare_runtime_tools.sh"; do
    [[ -f "${f}" ]] || { echo "${TAG} missing ${f}" >&2; exit 1; }
  done
  [[ -d "${ROOT}/example_test" ]] || { echo "${TAG} missing example_test" >&2; exit 1; }
  bb_pack_build_service "${bundle}/${BB_BUILD_NAME}"
  cp -f "${ROOT}/example_files/${BB_BUILD_NAME}.service" "${bundle}/"
  cp -f "${ROOT}/example_files/install_${BB_BUILD_NAME}.sh" "${bundle}/install_${BB_BUILD_NAME}.sh"
  cp -f "${ROOT}/scripts/check_host_env.sh" "${ROOT}/scripts/prepare_runtime_tools.sh" "${bundle}/"
  chmod a+x "${bundle}/install_${BB_BUILD_NAME}.sh" "${bundle}/check_host_env.sh" "${bundle}/prepare_runtime_tools.sh"
  mkdir -p "${bundle}/data" "${bundle}/conf"
  # 不把 config_example.yaml 打进包或装进 conf/config.yaml；首次启动由程序生成。
  cat > "${bundle}/BUILD_INFO.txt" <<SBINFO
product=${BB_BUILD_NAME}
project=${PROJECT_NAME}
version=${PROJECT_VERSION}
run_mode=${RUN_MODE}
goos=${GOOS_TARGET}
goarch=${GOARCH_TARGET}
uv_version=${BB_HOST_UV_PIN}
python_version=${BB_HOST_PYTHON_PIN}
runtimes=${PRODUCT_NAMES}
install_dir=~/.${BB_BUILD_NAME}
commit=${BB_BUILD_COMMIT}
commit_head=${BB_BUILD_HEAD}
dirty=${BB_BUILD_DIRTY}
build_time=${BB_BUILD_TIME}
SBINFO
  go run scripts/gen_release_assets.go unit-binary --dir "$bundle" >> "$bundle/BUILD_INFO.txt"
  # 复制已打包的套件并记录检查项。空值表示只检查运行环境。
  for product in ${PRODUCT_NAMES}; do
    up="$(echo "$product" | tr 'a-z' 'A-Z')"
    sub_var="PRODUCT_${up}_BUILD_SUBDIR"
    subdir="${!sub_var}"
    cp -a "${BUILD_MODE_ROOT}/${subdir}" "${bundle}/runtime/${subdir}"
    set_var="PRODUCT_${up}_CHECK_SET"
    printf 'check_set.%s=%s\n' "$product" "${!set_var}" >> "$bundle/BUILD_INFO.txt"
  done
  bb_source_stage_examples "$bundle" "$BB_BUILD_HEAD" pack
  bash "${ROOT}/scripts/write_update_materials.sh" "${bundle}"
  local zip_name="${BB_BUILD_NAME}_${GOOS_TARGET}_${GOARCH_TARGET}_${RUN_MODE}_${PROJECT_VERSION}.zip"
  local zip_path="${ROOT}/${UPLOAD_TMP_DIR}/${zip_name}"
  rm -f "${zip_path}"
  ( cd "${BUILD_MODE_ROOT}" && zip -qr "${zip_path}" "${BB_BUILD_NAME}" )
  echo "${TAG} packed ${UPLOAD_TMP_DIR}/${zip_name}"
}

# SDK 与 API 服务包分开构建、分开打包：产物在 bb_sdk_{server,client}/，不写入 bioBox/。
# SDK 归档须由仓库根 ./build.sh pack 预先构建。本脚本只打包已有产物。
bb_pack_sdks() {
  echo "${TAG} pack SDK libraries ${GOOS_TARGET}/${GOARCH_TARGET}"
  local kind subdir zip_name zip_path file
  for kind in ${SDK_NAMES}; do
    subdir="bb_sdk_${kind}"
    zip_name="${BB_BUILD_NAME}_sdk_${kind}_${GOOS_TARGET}_${GOARCH_TARGET}_${RUN_MODE}_${PROJECT_VERSION}.zip"
    zip_path="${ROOT}/${UPLOAD_TMP_DIR}/${zip_name}"
    [[ -d "${BUILD_MODE_ROOT}/${subdir}" ]] || { echo "${TAG} missing ${subdir}; build SDK first via ./build.sh pack" >&2; exit 1; }
    for file in "libbb_sdk_${kind}.a" "libbb_sdk_${kind}.h" BUILD_INFO.txt README.md; do
      [[ -s "$BUILD_MODE_ROOT/$subdir/$file" ]] || { echo "$TAG missing $subdir/$file; build SDK via ./build.sh pack" >&2; exit 1; }
    done
    rm -f "${zip_path}"
    ( cd "$BUILD_MODE_ROOT" && zip -q "$zip_path" "$subdir/" \
        "$subdir/libbb_sdk_${kind}.a" "$subdir/libbb_sdk_${kind}.h" \
        "$subdir/BUILD_INFO.txt" "$subdir/README.md" )
    echo "${TAG} packed ${UPLOAD_TMP_DIR}/${zip_name}"
  done
}

# 只清理当前目标架构和模式的历史 ZIP。另一个架构或模式可能正在同一轮
# build.sh pack 中保留，不能清空整个 upload_tmp_dir。
bb_pack_clean_zips() {
  local old_zip
  for old_zip in "${UPLOAD_TMP_DIR}"/*_"${GOOS_TARGET}"_"${GOARCH_TARGET}"_"${RUN_MODE}"_v*.zip; do
    [[ -e "${old_zip}" ]] || continue
    rm -f "${old_zip}"
  done
}

# 每个目标在独立子 shell 加载已校验的配置，避免串用上一目标的变量。
bb_pack_target() (
  local config_file="$1" mode="$2" export_file product
  export_file="$(mktemp tmp/pack-config.XXXXXX)"
  trap 'rm -f -- "$export_file"' EXIT
  go run scripts/gen_pre_build_config.go -export "$config_file" -pack > "$export_file"
  source "$export_file"
  if [[ "$PROJECT_NAME" != "$BB_BUILD_NAME" || "$PROJECT_VERSION" != "$BB_BUILD_VERSION" ]]; then
    echo "$TAG $config_file project or version differs from bb_config/config.go" >&2
    exit 1
  fi
  RUN_MODE="$mode"
  BUILD_MODE_ROOT="$BUILD_ROOT/$RUN_MODE"
  mkdir -p "$BUILD_MODE_ROOT" "$UPLOAD_TMP_DIR"
  bb_pack_clean_zips
  echo "$TAG project=$PROJECT_NAME version=$PROJECT_VERSION mode=$RUN_MODE target=$GOOS_TARGET/$GOARCH_TARGET"
  echo "$TAG commit=$BB_BUILD_COMMIT build_time=$BB_BUILD_TIME"
  for product in $PRODUCT_NAMES; do
    bb_pack_product "$product"
  done
  bb_pack_service
  bb_pack_sdks
)

bb_pack_main() {
  local mode=release arg cfg prior seen
  local -a configs=() unique=()
  [[ "${1:-}" != pack ]] || shift
  for arg in "$@"; do
    case "$arg" in
      -h|--help) bb_pack_usage; return 0 ;;
      release|test|debug) mode="$arg" ;;
      linux_amd64|linux_arm64) configs+=("bb_build/gen_pre_build_config_$arg.yaml") ;;
      both) configs+=(bb_build/gen_pre_build_config_linux_{amd64,arm64}.yaml) ;;
      *.yaml|*.yml) configs+=("$arg") ;;
      *) echo "$TAG unknown arg: $arg" >&2; bb_pack_usage >&2; return 2 ;;
    esac
  done
  if [[ ${#configs[@]} -eq 0 ]]; then
    configs=(bb_build/gen_pre_build_config_linux_{amd64,arm64}.yaml)
  fi
  for cfg in "${configs[@]}"; do
    [[ -f "$cfg" ]] || { echo "$TAG missing config: $cfg" >&2; return 1; }
    seen=0
    for prior in "${unique[@]:-}"; do
      [[ "$cfg" == "$prior" ]] && seen=1
    done
    [[ $seen -eq 0 ]] && unique+=("$cfg")
  done
  bb_pack_ensure_go
  bb_pack_ensure_zip
  mkdir -p tmp
  bb_build_read_metadata "$ROOT"
  echo "$TAG linux release pack mode=$mode"
  ./gen_test_ui.sh
  ./gen_frontend.sh
  for cfg in "${unique[@]}"; do
    bb_pack_target "$cfg" "$mode"
  done
  if [[ "$BB_BUILD_DIRTY" == 1 ]]; then
    echo "$TAG WARN: working tree dirty -> BUILD_INFO.commit=$BB_BUILD_COMMIT; commit then repack" >&2
  fi
  echo "$TAG done linux release pack"
}

bb_pack_main "$@"
