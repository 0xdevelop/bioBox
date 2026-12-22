#!/bin/bash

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
# 本机构建传入独立暂存目录，Linux 打包沿用原有 SDK 材料目录。
BUILD_MODE_ROOT="${1:-$PWD/../build/$RUN_MODE}"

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

# Darwin 的 C 符号多一个前导下划线。归档内不同对象之间的引用由已有定义满足。
bb_sdk_missing_xjb() {
    local nm_flags=(-P)
    # 部分 cgo 对象没有符号。只关闭这项提示，保留归档读取错误。
    if nm --help 2>&1 | grep -q -- '--quiet'; then
        nm_flags+=(--quiet)
    fi
    nm "${nm_flags[@]}" "$1" | awk '
        $1 ~ /^_?(XJB_|xjb_|fatal_)/ {
            if ($2 == "U") required[$1] = 1
            if ($2 == "T") provided[$1] = 1
        }
        END { for (s in required) if (!(s in provided)) print s }
    '
}

# c-archive 不合并外部静态库。沿用目标包的 cgo 链接参数选择库文件。
bb_sdk_embed_xjb() (
    local archive="$1" pkg="$2" missing lib extract_dir
    missing="$(bb_sdk_missing_xjb "$archive")"
    [[ -n "$missing" ]] || return 0

    lib="$(CGO_ENABLED=1 GOOS="$GOOS_TARGET" GOARCH="$GOARCH_TARGET" \
        go list -C .. -deps -f '{{range .CgoLDFLAGS}}{{println .}}{{end}}' "$pkg" |
        awk -F'[/\\\\]' '$NF ~ /^libxjb(_[[:alnum:]_]+)?[.]a$/')"
    if [[ ! -s "$lib" ]]; then
        echo "missing xjbBox static library for $pkg ($GOOS_TARGET/$GOARCH_TARGET): $lib" >&2
        exit 1
    fi
    extract_dir="$(mktemp -d "$(dirname "$archive")/.xjb-objects.XXXXXX")"
    trap 'rm -rf -- "$extract_dir"' EXIT
    (cd "$extract_dir" && ar x "$lib")
    # xjbBox 的 Windows 归档使用 .obj，Linux 和 macOS 使用 .o。
    shopt -s nullglob
    local objects=("$extract_dir"/*.o "$extract_dir"/*.obj)
    if [[ ${#objects[@]} -eq 0 ]]; then
        echo "no object files in $lib" >&2
        exit 1
    fi
    ar rs "$archive" "${objects[@]}"

    missing="$(bb_sdk_missing_xjb "$archive")"
    if [[ -n "$missing" ]]; then
        echo "unresolved xjbBox symbols in $archive: $missing" >&2
        exit 1
    fi
)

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
    local pkg="./bb_binarys/bb_sdk_${kind}"

    mkdir -p "${out_dir}"
    rm -f "${out_dir}/libbb_sdk_${kind}.a" "${out_dir}/libbb_sdk_${kind}.h" "${out_dir}/BUILD_INFO.txt" "${out_dir}/README.md"

    local go_version
    go_version=$(go version | awk '{print $3}')
    local ld_flags="-X main.mGitCommitHash=${commit_hash} -X main.mGitCommitTime=${build_time} -X main.mGoVersion=${go_version} -X main.mPackageOS=${GOOS_TARGET} -X main.mPackageTime=${build_time} -X main.mRunMode=${RUN_MODE} -s -w"

    echo "build bb_sdk_${kind} ${GOOS_TARGET}/${GOARCH_TARGET} c-archive ${RUN_MODE}"
    if [[ -n "${CC:-}" ]]; then
        CGO_ENABLED=1 GOOS="${GOOS_TARGET}" GOARCH="${GOARCH_TARGET}" CC="${CC}" \
            go build -C .. -buildmode=c-archive -o "${out_dir}/${libname}" -trimpath -ldflags "${ld_flags}" "${pkg}"
    else
        CGO_ENABLED=1 GOOS="${GOOS_TARGET}" GOARCH="${GOARCH_TARGET}" \
            go build -C .. -buildmode=c-archive -o "${out_dir}/${libname}" -trimpath -ldflags "${ld_flags}" "${pkg}"
    fi

    if [[ ! -s "${out_dir}/${libname}" || ! -s "${out_dir}/libbb_sdk_${kind}.h" ]]; then
        echo "failed to produce ${out_dir}/${libname} and header" >&2
        exit 1
    fi
    bb_sdk_embed_xjb "${out_dir}/${libname}" "$pkg"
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
