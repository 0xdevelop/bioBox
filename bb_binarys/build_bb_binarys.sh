#!/bin/bash
# 构建 SDK（server / client）的无系统依赖 C 归档：.a + .h。
# 以本脚本所在目录（bb_binarys/）为基准，经 ../ 引用主项目：../bb_config、../build。
# 不先 cd 到仓库根，也不把路径改成 ./bb_config。
# 产物写到 ../build/<mode>/bb_sdk_{server,client}/，不进入 API 服务程序目录，拷走也不影响服务包。
# 只由仓库根的 build.sh 调用；也可在本目录直接执行。
set -euo pipefail

cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

product_name=$(sed -nE 's/^[[:space:]]*ProjectName[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' ../bb_config/config.go | head -n1)
Product_version_key="ProjectVersion"
VersionFile=../bb_config/config.go
CURRENT_VERSION=$(sed -nE "s/^[[:space:]]*${Product_version_key}[[:space:]]*=[[:space:]]*\"([^\"]+)\".*/\\1/p" "$VersionFile" | head -n1)

if [[ -z "$product_name" || -z "$CURRENT_VERSION" ]]; then
    echo "failed to read ProjectName or ProjectVersion from ${VersionFile}" >&2
    exit 1
fi

RUN_MODE="${RUN_MODE:-release}"
build_path=../build
BUILD_MODE_ROOT="${build_path}/${RUN_MODE}"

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

# go 命令需要主项目模块根（本目录的 ../），用 -C 而不改变本脚本的工作目录。
gtgo_static_lib() {
    local dir
    dir="$(go list -C .. -m -f '{{.Dir}}' github.com/george012/gtbox 2>/dev/null || true)"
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

# 先进入产物目录，再对该目录里的相对路径做 ar（与 package_files / zip 一样）。
# 不要 cd 到临时目录后再对上一层的相对路径做 ar。
embed_gtgo_if_needed() {
    local kind="$1"
    local out_dir="${BUILD_MODE_ROOT}/bb_sdk_${kind}"
    local archive="libbb_sdk_${kind}.a"
    local here="$PWD"
    local gtgo extract_dir

    cd "${out_dir}"
    if ! nm -P "./${archive}" 2>/dev/null | awk '$1=="GT_MD5" && $2=="U" { found=1 } END { exit found?0:1 }'; then
        cd "${here}"
        return 0
    fi
    cd "${here}"

    gtgo="$(gtgo_static_lib)" || { echo "SDK archive needs gtgo static lib for ${GOOS_TARGET}/${GOARCH_TARGET}, but it was not found" >&2; exit 1; }
    [[ -s "${gtgo}" ]] || { echo "missing ${gtgo}" >&2; exit 1; }

    cd "${out_dir}"
    extract_dir="$(mktemp -d ./gtgo_objs.XXXXXX)"
    ( cd "${extract_dir}" && ar x "${gtgo}" )
    ar rs "./${archive}" "${extract_dir}"/*.o
    rm -rf "${extract_dir}"
    if ! nm -P "./${archive}" 2>/dev/null | awk '$1=="GT_MD5" && $2 ~ /^[TtDdRr]/ { found=1 } END { exit found?0:1 }'; then
        cd "${here}"
        echo "failed to embed gtgo symbols into ./${archive}" >&2
        exit 1
    fi
    cd "${here}"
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
    local out_dir="${BUILD_MODE_ROOT}/bb_sdk_${kind}"
    local libname="libbb_sdk_${kind}.a"
    # -o 相对模块根（../）；包路径也相对模块根。
    local out_from_mod="build/${RUN_MODE}/bb_sdk_${kind}/${libname}"
    local pkg="./bb_binarys/bb_sdk_${kind}"

    mkdir -p "${out_dir}"
    rm -f "${out_dir}/libbb_sdk_${kind}.a" "${out_dir}/libbb_sdk_${kind}.h" "${out_dir}/BUILD_INFO.txt" "${out_dir}/README.md"

    local go_version
    go_version=$(go version | awk '{print $3}')
    local ld_flags="-X main.mGitCommitHash=${commit_hash} -X main.mGitCommitTime=${build_time} -X main.mGoVersion=${go_version} -X main.mPackageOS=${GOOS_TARGET} -X main.mPackageTime=${build_time} -X main.mRunMode=${RUN_MODE} -s -w"

    echo "build bb_sdk_${kind} ${GOOS_TARGET}/${GOARCH_TARGET} c-archive ${RUN_MODE}"
    if [[ -n "${CC:-}" ]]; then
        CGO_ENABLED=1 GOOS="${GOOS_TARGET}" GOARCH="${GOARCH_TARGET}" CC="${CC}" \
            go build -C .. -buildmode=c-archive -o "${out_from_mod}" -trimpath -ldflags "${ld_flags}" "${pkg}"
    else
        CGO_ENABLED=1 GOOS="${GOOS_TARGET}" GOARCH="${GOARCH_TARGET}" \
            go build -C .. -buildmode=c-archive -o "${out_from_mod}" -trimpath -ldflags "${ld_flags}" "${pkg}"
    fi

    if [[ ! -s "${out_dir}/${libname}" || ! -s "${out_dir}/libbb_sdk_${kind}.h" ]]; then
        echo "failed to produce ${out_dir}/${libname} and header" >&2
        exit 1
    fi
    # c-archive 不会把 #cgo LDFLAGS 里的静态库打进 .a；把本仓已依赖的 gtgo 静态库并进去，
    # 保证拷走的 SDK 归档可独立链接，不额外依赖系统里的 gtgo。
    embed_gtgo_if_needed "${kind}"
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
