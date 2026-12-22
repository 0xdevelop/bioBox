# 构建脚本共用的函数。被 source 时不执行构建，不改工作目录或 shell 选项。

# 从指定仓库读取程序标识和本次构建信息。BB_BUILD_* 是输出，不能由宿主指定。
bb_build_read_metadata() {
    local root="$1" file="$1/bb_config/config.go" status
    BB_BUILD_NAME=$(sed -nE 's/^[[:space:]]*ProjectName[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$file" | head -n1)
    BB_BUILD_VERSION=$(sed -nE 's/^[[:space:]]*ProjectVersion[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$file" | head -n1)
    if [[ -z "$BB_BUILD_NAME" || -z "$BB_BUILD_VERSION" ]]; then
        echo "failed to read ProjectName or ProjectVersion from $file" >&2
        return 1
    fi
    BB_BUILD_HEAD=$(git -C "$root" rev-parse --verify HEAD)
    BB_BUILD_COMMIT_TIME=$(TZ=UTC0 git -C "$root" show -s --date=format-local:%Y-%m-%d_%H:%M:%S --format=%cd "$BB_BUILD_HEAD")
    BB_BUILD_TIME=$(date -u +'%Y-%m-%d_%H:%M:%S')
    status=$(git -C "$root" status --porcelain)
    BB_BUILD_COMMIT="$BB_BUILD_HEAD"
    BB_BUILD_DIRTY=0
    if [[ -n "$status" ]]; then
        BB_BUILD_COMMIT+="-dirty"
        BB_BUILD_DIRTY=1
    fi
}

# 主程序与 C SDK 按同一目标选择编译器。只在交叉编译时读取对应架构的覆盖项。
bb_build_linux_cc() {
    local arch="$1" var="CC_linux_$1" cc
    if [[ "$(go env GOHOSTOS)" == linux && "$(go env GOHOSTARCH)" == "$arch" ]]; then
        cc="${CC:-gcc}"
    else
        case "$arch" in
            amd64) cc="${!var:-x86_64-linux-gnu-gcc}" ;;
            arm64) cc="${!var:-aarch64-linux-gnu-gcc}" ;;
            *) echo "no cross compiler mapping for linux/$arch" >&2; return 1 ;;
        esac
    fi
    command -v "$cc" >/dev/null 2>&1 || { echo "compiler not found for linux/$arch: $cc" >&2; return 1; }
    printf '%s\n' "$cc"
}
