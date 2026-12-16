#!/bin/bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
ROOT="$PWD"
source scripts/repo_src_defaults.sh

bb_build_usage() {
    cat <<'EOF'
Usage: ./build.sh [all] [release|test|debug]
       ./build.sh pack [release|test|debug] [linux_amd64|linux_arm64|both|*.yaml]

Default and all build for this machine into build/local/<mode>/ (default release).
Only pack produces Linux deployment packages in build/upload_tmp_dir/.
Builds never prepare a runtime. See ./prepare_runtime.sh --help.
EOF
}

# SDK 总构建脚本只允许由本文件调用。pack 先按 arch 构建 SDK，再交给
# linux_release_pack.sh 只打包已有产物（它不得直接调用 bb_binarys）。
sdk_cc() {
    local goos="$1" goarch="$2"
    local host_os host_arch
    host_os="$(go env GOHOSTOS)"
    host_arch="$(go env GOHOSTARCH)"
    if [[ "${host_os}" == "${goos}" && "${host_arch}" == "${goarch}" ]]; then
        if [[ -n "${CC:-}" ]]; then
            echo "${CC}"
        elif [[ "${goos}" == "linux" ]]; then
            echo "gcc"
        else
            echo "cc"
        fi
        return 0
    fi
    local var="CC_${goos}_${goarch}" cc
    case "${goarch}" in
        amd64) cc="${!var:-x86_64-linux-gnu-gcc}" ;;
        arm64) cc="${!var:-aarch64-linux-gnu-gcc}" ;;
        *) echo "no cross compiler mapping for ${goarch}" >&2; exit 1 ;;
    esac
    command -v "${cc}" >/dev/null 2>&1 \
        || { echo "cross compiler ${cc} not found for ${goos}/${goarch} (set ${var})" >&2; exit 1; }
    echo "${cc}"
}

pack_arch_from_arg() {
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
invoke_linux_pack() {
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
        t="$(pack_arch_from_arg "${a}")"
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
        cc="$(sdk_cc linux "${goarch}")"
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
        invoke_linux_pack "$@"
        exit 0
        ;;
    all)
        shift
        # 仅带明确的 Linux 目标时兼容旧打包命令。
        case "${1:-}" in
            release|test|debug)
                if [[ $# -gt 1 ]]; then
                    case "$2" in
                        linux_amd64|linux_arm64|both|*.yaml|*.yml) invoke_linux_pack "$@"; exit 0 ;;
                    esac
                fi
                ;;
        esac
        ;;
esac

case "${1:-release}" in
    linux_amd64|linux_arm64|both|*.yaml|*.yml) invoke_linux_pack "$@"; exit 0 ;;
    release|test|debug) RUN_MODE="${1:-release}" ;;
    *) bb_build_usage >&2; exit 2 ;;
esac
[[ $# -le 1 ]] || { bb_build_usage >&2; exit 2; }

product_name=$(sed -nE 's/^[[:space:]]*ProjectName[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' ./bb_config/config.go | head -n1)
Product_version_key="ProjectVersion"
VersionFile=./bb_config/config.go
CURRENT_VERSION=$(sed -nE "s/^[[:space:]]*${Product_version_key}[[:space:]]*=[[:space:]]*\"([^\"]+)\".*/\\1/p" "$VersionFile" | head -n1)

if [[ -z "$product_name" || -z "$CURRENT_VERSION" ]]; then
    echo "failed to read ProjectName or ProjectVersion from ${VersionFile}" >&2
    exit 1
fi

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
    local commit_hash commit_date formatted_time build_time go_version ld_flags
    local bin_name="$product_name" OS_TYPE
    local output="build/local/${RUN_MODE}"
    export GOOS="$(go env GOHOSTOS)" GOARCH="$(go env GOHOSTARCH)" CGO_ENABLED=1
    case "$GOOS" in
        darwin) OS_TYPE=Darwin ;;
        linux) OS_TYPE=Linux ;;
        windows) OS_TYPE=Windows; bin_name="${product_name}.exe" ;;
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
    commit_hash=$(git rev-parse HEAD)
    commit_date=$(git show -s --format=%ci HEAD)
    if [[ "$OS_TYPE" == Darwin ]]; then
        formatted_time=$(date -u -j -f "%Y-%m-%d %H:%M:%S %z" "$commit_date" "+%Y-%m-%d_%H:%M:%S")
    else
        formatted_time=$(date -u -d "$commit_date" "+%Y-%m-%d_%H:%M:%S")
    fi
    build_time=$(date -u +'%Y-%m-%d_%H:%M:%S')
    ld_flags="-X main.mGitCommitHash=$commit_hash -X main.mGitCommitTime=$formatted_time -X main.mGoVersion=$go_version -X main.mPackageOS=$OS_TYPE -X main.mPackageTime=$build_time -X main.mRunMode=$RUN_MODE -s -w"

    echo "build $product_name $OS_TYPE $GOARCH $RUN_MODE"
    mkdir -p "$local_stage/$product_name"/{conf,data}
    go build -o "$local_stage/$product_name/$bin_name" -trimpath -ldflags "$ld_flags" .
    chmod a+x "$local_stage/$product_name/$bin_name"
    bb_source_stage_examples "$local_stage/$product_name" "$commit_hash" local
    RUN_MODE="$RUN_MODE" GOOS_TARGET="$GOOS" GOARCH_TARGET="$GOARCH" \
        bash ./bb_binarys/build_bb_binarys.sh "$local_stage"

    (
        cd "$local_stage"
        suffix="${GOOS}_${RUN_MODE}_${CURRENT_VERSION}.zip"
        bb_build_local_zip "${product_name}_$suffix" "$product_name"
        bb_build_local_zip "${product_name}_sdk_server_$suffix" bb_sdk_server
        bb_build_local_zip "${product_name}_sdk_client_$suffix" bb_sdk_client
    )
    mkdir -p "$output"
    # 仅清理本机构建目录中本次未收录的清单项，避免上次检出的示例留在解压目录。
    local row file
    for row in "${BB_SOURCE_EXAMPLES[@]}"; do
        read -r _ _ file <<< "$row"
        file="$product_name/example_datas/files/$file"
        [[ -f "$local_stage/$file" ]] || rm -f "$output/$file"
    done
    cp -R "$local_stage/." "$output/"
    echo "Local build complete: $output/"
}

bb_build_local
