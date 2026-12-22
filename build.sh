#!/bin/bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
ROOT="$PWD"
source scripts/repo_src_defaults.sh
source bb_build/build_common.sh

bb_build_usage() {
    cat <<'EOF'
Usage: ./build.sh [all] [release|test|debug]
       ./build.sh pack [release|test|debug] [linux_amd64|linux_arm64|both|*.yaml]

Default and all build for this machine into build/local/<mode>/ (default release).
Only pack produces Linux deployment packages in build/upload_tmp_dir/.
Builds never prepare a runtime. See ./prepare_runtime.sh --help.
EOF
}

bb_build_arch_from_arg() {
    local arg="$1"
    case "${arg}" in
        linux_amd64|linux_arm64) echo "${arg}" ;;
        both) echo "both" ;;
        *linux_amd64*) echo "linux_amd64" ;;
        *linux_arm64*) echo "linux_arm64" ;;
        *)
            echo "cannot derive linux arch from ${arg}; use linux_amd64 or linux_arm64" >&2
            exit 2
            ;;
    esac
}

# 对每个目标 arch：先经本脚本调用 bb_binarys/build_bb_binarys.sh，再只打包。
bb_build_pack_linux() {
    local mode="release"
    local arch_args=()
    local a t targets=() seen cc goarch d
    for a in "$@"; do
        case "${a}" in
            --help|-h) bb_build_usage; return 0 ;;
            release|test|debug) mode="${a}" ;;
            linux_amd64|linux_arm64|both|*.yaml|*.yml) arch_args+=("${a}") ;;
            *)
                echo "unknown pack arg: ${a}" >&2
                exit 2
                ;;
        esac
    done
    if [[ ${#arch_args[@]} -eq 0 ]]; then
        arch_args=(linux_amd64 linux_arm64)
    fi
    for a in "${arch_args[@]}"; do
        t="$(bb_build_arch_from_arg "${a}")"
        if [[ "${t}" == "both" ]]; then
            targets+=(linux_amd64 linux_arm64)
        else
            targets+=("${t}")
        fi
    done
    local dedup=()
    for t in "${targets[@]}"; do
        seen=0
        for d in "${dedup[@]:-}"; do
            [[ "${d}" == "${t}" ]] && seen=1 && break
        done
        [[ ${seen} -eq 0 ]] && dedup+=("${t}")
    done
    for t in "${dedup[@]}"; do
        goarch="${t#linux_}"
        cc="$(bb_build_linux_cc "$goarch")"
        echo "build SDK c-archives linux/${goarch} via bb_binarys/"
        RUN_MODE="${mode}" GOOS_TARGET="linux" GOARCH_TARGET="${goarch}" CC="${cc}" \
            bash ./bb_binarys/build_bb_binarys.sh
        bash ./scripts/linux_release_pack.sh "${mode}" "${t}"
    done
}

case "${1:-}" in
    --help|-h) bb_build_usage; exit 0 ;;
    protenix|pxdesign)
        echo "Runtime preparation moved to ./prepare_runtime.sh $1" >&2
        exit 2
        ;;
    pack)
        shift
        bb_build_pack_linux "$@"
        exit 0
        ;;
    all)
        shift
        # 仅带明确的 Linux 目标时兼容旧打包命令。
        case "${1:-}" in
            release|test|debug)
                if [[ $# -gt 1 ]]; then
                    case "$2" in
                        linux_amd64|linux_arm64|both|*.yaml|*.yml) bb_build_pack_linux "$@"; exit 0 ;;
                    esac
                fi
                ;;
        esac
        ;;
esac

case "${1:-release}" in
    linux_amd64|linux_arm64|both|*.yaml|*.yml) bb_build_pack_linux "$@"; exit 0 ;;
    release|test|debug) RUN_MODE="${1:-release}" ;;
    *) bb_build_usage >&2; exit 2 ;;
esac
[[ $# -le 1 ]] || { bb_build_usage >&2; exit 2; }

bb_build_local_zip() {
    local archive="$1" dir="$2"
    if [[ "$OS_TYPE" == Windows ]]; then
        7z a "$archive" "$dir" >/dev/null
        7z t "$archive" >/dev/null
    else
        zip -qr "$archive" "$dir"
        unzip -tq "$archive" >/dev/null
    fi
}

# 只归档本次构建产生的文件，避免把本机运行后留下的配置和数据带入 ZIP。
bb_build_local() {
    bb_build_read_metadata "$ROOT"
    local go_version ld_flags local_stage
    local bin_name="$BB_BUILD_NAME" OS_TYPE
    local output="build/local/${RUN_MODE}"
    export GOOS="$(go env GOHOSTOS)" GOARCH="$(go env GOHOSTARCH)" CGO_ENABLED=1
    case "$GOOS" in
        darwin) OS_TYPE=Darwin ;;
        linux) OS_TYPE=Linux ;;
        windows) OS_TYPE=Windows; bin_name="${BB_BUILD_NAME}.exe" ;;
        *) echo "Unsupported host OS: $GOOS" >&2; exit 1 ;;
    esac
    if [[ "$RUN_MODE" == test ]]; then
        go run scripts/gen_release_assets.go self-test
    fi
    ./gen_test_ui.sh
    ./gen_frontend.sh

    mkdir -p tmp
    local_stage="$(mktemp -d "$PWD/tmp/biobox-local.XXXXXX")"
    trap 'rm -rf "$local_stage"' EXIT
    go_version=$(go version | awk '{print $3}')
    ld_flags="-X main.mGitCommitHash=$BB_BUILD_HEAD -X main.mGitCommitTime=$BB_BUILD_COMMIT_TIME -X main.mGoVersion=$go_version -X main.mPackageOS=$OS_TYPE -X main.mPackageTime=$BB_BUILD_TIME -X main.mRunMode=$RUN_MODE -s -w"

    echo "build $BB_BUILD_NAME $OS_TYPE $GOARCH $RUN_MODE"
    mkdir -p "$local_stage/$BB_BUILD_NAME"/{conf,data}
    go build -o "$local_stage/$BB_BUILD_NAME/$bin_name" -trimpath -ldflags "$ld_flags" .
    chmod a+x "$local_stage/$BB_BUILD_NAME/$bin_name"
    bb_source_stage_examples "$local_stage/$BB_BUILD_NAME" "$BB_BUILD_HEAD" local
    RUN_MODE="$RUN_MODE" GOOS_TARGET="$GOOS" GOARCH_TARGET="$GOARCH" \
        bash ./bb_binarys/build_bb_binarys.sh "$local_stage"

    (
        cd "$local_stage"
        suffix="${GOOS}_${RUN_MODE}_${BB_BUILD_VERSION}.zip"
        bb_build_local_zip "${BB_BUILD_NAME}_$suffix" "$BB_BUILD_NAME"
        for sdk_dir in bb_sdk_*/; do
            sdk_dir="${sdk_dir%/}"
            bb_build_local_zip "${BB_BUILD_NAME}_${sdk_dir#bb_}_$suffix" "$sdk_dir"
        done
    )
    # local_stage 是完整的本次构建快照。成功后整体替换模式目录，避免旧 ZIP、
    # 旧示例或本机运行残留随 cp -R 留在下次构建结果中。
    mkdir -p "$(dirname "$output")"
    rm -rf "$output"
    mv "$local_stage" "$output"
    trap - EXIT
    echo "Local build complete: $output/"
}

bb_build_local
