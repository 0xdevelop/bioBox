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
    BB_BUILD_GO_VERSION=$(go env GOVERSION)
    status=$(git -C "$root" status --porcelain)
    BB_BUILD_COMMIT="$BB_BUILD_HEAD"
    BB_BUILD_DIRTY=0
    if [[ -n "$status" ]]; then
        BB_BUILD_COMMIT+="-dirty"
        BB_BUILD_DIRTY=1
    fi
}

# 主程序和 C 归档共用的构建记录。调用方在编译前补齐该产物独有的字段。
bb_build_binary_info() {
    local product=$1 os=$2 arch=$3
    cat <<INFO
product=$product
project=$BB_BUILD_NAME
version=$BB_BUILD_VERSION
run_mode=$RUN_MODE
goos=$os
goarch=$arch
commit=$BB_BUILD_COMMIT
commit_head=$BB_BUILD_HEAD
dirty=$BB_BUILD_DIRTY
build_time=$BB_BUILD_TIME
commit_time=$BB_BUILD_COMMIT_TIME
go_version=$BB_BUILD_GO_VERSION
INFO
}

# -X 的字符串保留清单换行。Linux 整合包另带编译前清单摘要，供安装脚本静态核对。
bb_build_ldflags() {
    local os=$1 info=$2 digest=${3:-}
    [[ -n "$info" && "$info" != *"'"* ]] || { echo 'invalid binary build information' >&2; return 1; }
    BB_BUILD_LDFLAGS="-X main.mGitCommitHash=$BB_BUILD_HEAD -X main.mGitCommitTime=$BB_BUILD_COMMIT_TIME -X main.mGoVersion=$BB_BUILD_GO_VERSION -X main.mPackageOS=$os -X main.mPackageTime=$BB_BUILD_TIME -X main.mRunMode=$RUN_MODE -s -w"
    BB_BUILD_LDFLAGS+=" -X 'main.mBuildInfo=$info'"
    if [[ -n "$digest" ]]; then
        [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || return 1
        BB_BUILD_LDFLAGS+=" -X main.mBuildInfoDigest=bioBox.build-info.sha256=$digest"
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
