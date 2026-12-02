#!/bin/bash
# 构建 SDK（server / client）的无系统依赖 C 归档：.a + .h。
# 从仓库根或本目录调用均可；产物写到 build/<mode>/bb_sdk_{server,client}/，
# 不进入 API 服务程序目录，拷走也不影响服务包。
set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
project_path=$(cd "${script_dir}/.." && pwd)
cd "${project_path}"

product_name=$(sed -nE 's/^[[:space:]]*ProjectName[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' ./bb_config/config.go | head -n1)
Product_version_key="ProjectVersion"
VersionFile=./bb_config/config.go
CURRENT_VERSION=$(sed -nE "s/^[[:space:]]*${Product_version_key}[[:space:]]*=[[:space:]]*\"([^\"]+)\".*/\\1/p" "$VersionFile" | head -n1)

if [[ -z "$product_name" || -z "$CURRENT_VERSION" ]]; then
    echo "failed to read ProjectName or ProjectVersion from ${VersionFile}" >&2
    exit 1
fi

RUN_MODE="${RUN_MODE:-release}"
build_path="${project_path}/build"
BUILD_MODE_ROOT="${BUILD_MODE_ROOT:-${build_path}/${RUN_MODE}}"

if [[ -z "${GOOS_TARGET:-}" ]]; then
    GOOS_TARGET="$(go env GOOS)"
fi
if [[ -z "${GOARCH_TARGET:-}" ]]; then
    GOARCH_TARGET="$(go env GOARCH)"
fi

if [[ -z "${commit_hash:-}" ]]; then
    commit_hash="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
fi
if [[ -z "${build_time:-}" ]]; then
    build_time="$(date -u +'%Y-%m-%d_%H:%M:%S')"
fi
if [[ -z "${commit_dirty:-}" || -z "${commit_for_info:-}" ]]; then
    if [[ -n "$(git status --porcelain 2>/dev/null || true)" ]]; then
        commit_dirty=1
        commit_for_info="${commit_hash}-dirty"
    else
        commit_dirty=0
        commit_for_info="${commit_hash}"
    fi
fi

gtgo_static_lib() {
    local dir
    dir="$(go list -m -f '{{.Dir}}' github.com/george012/gtbox 2>/dev/null || true)"
    if [[ -z "${dir}" ]]; then
        return 1
    fi
    case "${GOOS_TARGET}_${GOARCH_TARGET}" in
        linux_arm64) echo "${dir}/libs/gtgo/linux/libgtgo_arm64.a" ;;
        linux_amd64) echo "${dir}/libs/gtgo/linux/libgtgo.a" ;;
        darwin_arm64) echo "${dir}/libs/gtgo/darwin/libgtgo_arm64.a" ;;
        darwin_amd64) echo "${dir}/libs/gtgo/darwin/libgtgo.a" ;;
        windows_amd64) echo "${dir}/libs/gtgo/windows/libgtgo.a" ;;
        *) return 1 ;;
    esac
}

embed_gtgo_if_needed() {
    # pack 传入的 BUILD_MODE_ROOT 是相对仓库根的（如 build/release）。
    # 下面会 cd 到临时目录再 ar，必须先把归档改成绝对路径，否则会出现
    # ar: build/release/bb_sdk_server/libbb_sdk_server.a: No such file or directory
    local archive="$1"
    if [[ "${archive}" != /* ]]; then
        archive="${project_path}/${archive}"
    fi
    if ! nm -P "${archive}" 2>/dev/null | awk '$1=="GT_MD5" && $2=="U" { found=1 } END { exit found?0:1 }'; then
        return 0
    fi
    local gtgo
    gtgo="$(gtgo_static_lib)" || { echo "SDK archive needs gtgo static lib for ${GOOS_TARGET}/${GOARCH_TARGET}, but it was not found" >&2; exit 1; }
    [[ -s "${gtgo}" ]] || { echo "missing ${gtgo}" >&2; exit 1; }
    if [[ "${gtgo}" != /* ]]; then
        gtgo="${project_path}/${gtgo}"
    fi
    local tmp
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/bb_sdk_gtgo.XXXXXX")"
    (
        cd "${tmp}"
        ar x "${gtgo}"
        ar rs "${archive}" ./*.o
    )
    rm -rf "${tmp}"
    if ! nm -P "${archive}" 2>/dev/null | awk '$1=="GT_MD5" && $2 ~ /^[TtDdRr]/ { found=1 } END { exit found?0:1 }'; then
        echo "failed to embed gtgo symbols into ${archive}" >&2
        exit 1
    fi
}

write_sdk_readme() {
    local kind="$1" out_dir="$2" prefix="$3"
    cat > "${out_dir}/README.md" <<README
${product_name} SDK ${kind} (${CURRENT_VERSION})

This directory is a closed SDK package: libbb_sdk_${kind}.a and libbb_sdk_${kind}.h.
Public C symbols use the ${prefix}_ prefix. Copy these files independently of the
${product_name} API service package; the service program does not load them at runtime.
README
}

write_sdk_build_info() {
    local kind="$1" out_dir="$2"
    cat > "${out_dir}/BUILD_INFO.txt" <<INFO
product=bb_sdk_${kind}
project=${product_name}
version=${CURRENT_VERSION}
run_mode=${RUN_MODE}
goos=${GOOS_TARGET}
goarch=${GOARCH_TARGET}
commit=${commit_for_info}
commit_head=${commit_hash}
dirty=${commit_dirty}
build_time=${build_time}
INFO
}

build_one_sdk() {
    local kind="$1"
    local prefix="$2"
    local pkg="./bb_binarys/bb_sdk_${kind}"
    local out_dir="${BUILD_MODE_ROOT}/bb_sdk_${kind}"
    local libname="libbb_sdk_${kind}.a"

    mkdir -p "${out_dir}"
    rm -f "${out_dir}/libbb_sdk_${kind}.a" "${out_dir}/libbb_sdk_${kind}.h" "${out_dir}/BUILD_INFO.txt" "${out_dir}/README.md"

    local go_version
    go_version=$(go version | awk '{print $3}')
    local ld_flags="-X main.mGitCommitHash=${commit_hash} -X main.mGitCommitTime=${build_time} -X main.mGoVersion=${go_version} -X main.mPackageOS=${GOOS_TARGET} -X main.mPackageTime=${build_time} -X main.mRunMode=${RUN_MODE} -s -w"

    echo "build bb_sdk_${kind} ${GOOS_TARGET}/${GOARCH_TARGET} c-archive ${RUN_MODE}"
    if [[ -n "${CC:-}" ]]; then
        CGO_ENABLED=1 GOOS="${GOOS_TARGET}" GOARCH="${GOARCH_TARGET}" CC="${CC}" \
            go build -buildmode=c-archive -o "${out_dir}/${libname}" -trimpath -ldflags "${ld_flags}" "${pkg}"
    else
        CGO_ENABLED=1 GOOS="${GOOS_TARGET}" GOARCH="${GOARCH_TARGET}" \
            go build -buildmode=c-archive -o "${out_dir}/${libname}" -trimpath -ldflags "${ld_flags}" "${pkg}"
    fi

    if [[ ! -s "${out_dir}/${libname}" || ! -s "${out_dir}/libbb_sdk_${kind}.h" ]]; then
        echo "failed to produce ${out_dir}/${libname} and header" >&2
        exit 1
    fi
    # c-archive 不会把 #cgo LDFLAGS 里的静态库打进 .a；把本仓已依赖的 gtgo 静态库并进去，
    # 保证拷走的 SDK 归档可独立链接，不额外依赖系统里的 gtgo。
    embed_gtgo_if_needed "${out_dir}/${libname}"
    if ! grep -q "${prefix}_" "${out_dir}/libbb_sdk_${kind}.h"; then
        echo "generated header missing public ${prefix}_ symbols" >&2
        exit 1
    fi
    write_sdk_build_info "${kind}" "${out_dir}"
    write_sdk_readme "${kind}" "${out_dir}" "${prefix}"
}

function build_bb_sdk_client() {
    build_one_sdk client BB_C
}

function build_bb_sdk_servers() {
    build_one_sdk server BB_S
}

function build_bb_sdks() {
    build_bb_sdk_servers
    build_bb_sdk_client
}

build_bb_sdks
