#!/bin/bash

set -euo pipefail

cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source ../bb_build/build_common.sh
bb_build_read_metadata ..

RUN_MODE="${RUN_MODE:-release}"
case "$RUN_MODE" in
    release|test|debug) ;;
    *) echo "invalid SDK build mode: $RUN_MODE" >&2; exit 2 ;;
esac
# 本机构建传入独立暂存目录，Linux 打包沿用原有 SDK 材料目录。
BUILD_MODE_ROOT="${1:-$PWD/../build/$RUN_MODE}"

if [[ -z "${GOOS_TARGET:-}" ]]; then
    GOOS_TARGET="$(go env GOOS)"
fi
if [[ -z "${GOARCH_TARGET:-}" ]]; then
    GOARCH_TARGET="$(go env GOARCH)"
fi

# 交叉编译时用目标编译器配套的归档工具。宿主 ar 可能无法识别目标库的成员名。
sdk_ar=ar
sdk_nm=nm
if [[ -n "${CC:-}" ]]; then
    sdk_ar="$("$CC" -print-prog-name=ar)"
    sdk_nm="$("$CC" -print-prog-name=nm)"
fi

# Darwin 的 C 符号多一个前导下划线。归档内不同对象之间的引用由已有定义满足。
bb_sdk_missing_xjb() {
    local nm_flags=(-P)
    # 部分 cgo 对象没有符号。只关闭这项提示，保留归档读取错误。
    if "$sdk_nm" --help 2>&1 | grep -q -- '--quiet'; then
        nm_flags+=(--quiet)
    fi
    "$sdk_nm" "${nm_flags[@]}" "$1" | awk '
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
    (cd "$extract_dir" && "$sdk_ar" x "$lib")
    # xjbBox 的 Windows 归档使用 .obj，Linux 和 macOS 使用 .o。
    shopt -s nullglob
    local objects=("$extract_dir"/*.o "$extract_dir"/*.obj)
    if [[ ${#objects[@]} -eq 0 ]]; then
        echo "no object files in $lib" >&2
        exit 1
    fi
    "$sdk_ar" rs "$archive" "${objects[@]}"

    missing="$(bb_sdk_missing_xjb "$archive")"
    if [[ -n "$missing" ]]; then
        echo "unresolved xjbBox symbols in $archive: $missing" >&2
        exit 1
    fi
)

bb_sdk_write_readme() {
    local kind="$1" out_dir="$2" prefix="$3"
    cat > "${out_dir}/README.md" <<README
${BB_BUILD_NAME} SDK ${kind} (${BB_BUILD_VERSION})

This directory is a closed SDK package: libbb_sdk_${kind}.a and libbb_sdk_${kind}.h.
Public C symbols use the ${prefix}_ prefix. Copy these files independently of the
${BB_BUILD_NAME} API service package; the service program does not load them at runtime.
README
}

bb_sdk_write_info() {
    local kind="$1" out_dir="$2"
    cat > "${out_dir}/BUILD_INFO.txt" <<INFO
product=bb_sdk_${kind}
project=${BB_BUILD_NAME}
version=${BB_BUILD_VERSION}
run_mode=${RUN_MODE}
goos=${GOOS_TARGET}
goarch=${GOARCH_TARGET}
commit=${BB_BUILD_COMMIT}
commit_head=${BB_BUILD_HEAD}
dirty=${BB_BUILD_DIRTY}
build_time=${BB_BUILD_TIME}
INFO
}

bb_sdk_build_one() {
    local kind="$1"
    local prefix="$2"
    local out_dir="${BUILD_MODE_ROOT}/bb_sdk_${kind}"
    local libname="libbb_sdk_${kind}.a"
    local pkg="./bb_binarys/bb_sdk_${kind}"

    mkdir -p "${out_dir}"
    rm -f "${out_dir}/libbb_sdk_${kind}.a" "${out_dir}/libbb_sdk_${kind}.h" "${out_dir}/BUILD_INFO.txt" "${out_dir}/README.md"

    local go_version
    go_version=$(go version | awk '{print $3}')
    local ld_flags="-X main.mGitCommitHash=${BB_BUILD_HEAD} -X main.mGitCommitTime=${BB_BUILD_COMMIT_TIME} -X main.mGoVersion=${go_version} -X main.mPackageOS=${GOOS_TARGET} -X main.mPackageTime=${BB_BUILD_TIME} -X main.mRunMode=${RUN_MODE} -s -w"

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
    bb_sdk_write_info "${kind}" "${out_dir}"
    bb_sdk_write_readme "${kind}" "${out_dir}" "${prefix}"
}

sdk_targets="$(go run -C .. scripts/gen_pre_build_config.go -sdks)"
while read -r kind prefix; do
    bb_sdk_build_one "$kind" "$prefix"
done <<< "$sdk_targets"
