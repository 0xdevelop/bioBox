#!/usr/bin/env bash

set -euo pipefail
archive="$1"
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "${repo_root}"
ROOT="$repo_root"
source scripts/repo_src_defaults.sh
mkdir -p tmp
stage=$(mktemp -d tmp/bundle-resource-smoke.XXXXXX)
trap 'rm -rf "$stage"' EXIT
unzip -q "$archive" -d "$stage"
root="$(cd "$stage/bioBox" && pwd)"
[[ -f "$root/example_datas/README.md" ]] || { echo 'bundle missing example_datas' >&2; exit 1; }
for script in bioBox check_host_env.sh install_bioBox.sh example_datas/bbcall.sh; do
    [[ -x "$root/$script" ]] || { echo "bundle missing executable $script" >&2; exit 1; }
done
# 用已核对的包内安装脚本检查实际交付清单。加载函数不进入安装菜单。
cmp example_files/install_bioBox.sh "$root/install_bioBox.sh"
cmp scripts/check_host_env.sh "$root/check_host_env.sh"
[[ ! -e "$root/prepare_runtime_tools.sh" ]] || { echo 'unexpected shared tool installer' >&2; exit 1; }
source "$root/install_bioBox.sh"
bb_install_check_package
[[ -n "$BB_INSTALL_UNIT_BINARY_SHA256" ]] || { echo 'bundle missing user_unit_by_prefix_binary_sha256' >&2; exit 1; }
# 编译后才计算可执行文件自身的摘要，其他记录必须和 version 返回的逐字一致。
"$root/bioBox" version --build-info > "$stage/build-info.txt"
sed '/^user_unit_by_prefix_binary_sha256=/d' "$root/BUILD_INFO.txt" | cmp - "$stage/build-info.txt" || {
    echo 'embedded build information differs from the service bundle' >&2; exit 1
}
# version 显示提交前十位。完整提交已由上传检查读取 ELF 内的 Go 构建信息核对。
"$root/bioBox" version > "$stage/version.txt"
awk '
    NR == FNR { split($0, pair, "="); info[pair[1]] = pair[2]; next }
    { shown[tolower($NF)] = 1 }
    END {
        if (!(info["version"] in shown) || !(info["run_mode"] in shown) ||
            !(substr(info["commit_head"], 1, 10) in shown)) exit 1
    }
' "$root/BUILD_INFO.txt" "$stage/version.txt" || {
    echo "bioBox version, mode or commit does not match BUILD_INFO.txt" >&2; exit 1
}
for row in "${BB_SOURCE_EXAMPLES[@]}"; do
    read -r suite path file <<< "$row"
    data="example_datas/files/$file"
    sha=$(cat "$root/runtime/$suite/src/SRC_SHA")
    [[ "$sha" =~ ^[a-f0-9]{40}$ && -s "$root/$data" ]] || { echo "missing $suite example or SHA" >&2; exit 1; }
    cmp "$root/$data" "$root/runtime/$suite/$path"
    grep -Fq "@$sha/$path" "$root/example_datas/INDEX.md"
    grep -Fxq "$data" "$root/UPDATE_LIST.txt"
done
grep -Fxq 'example_datas/INDEX.md' "$root/UPDATE_LIST.txt"
for suite in "${RUNTIME_APPS[@]}"; do
    up=$(echo "$suite" | tr 'a-z-' 'A-Z_')
    unset "${up}_ENV_FILE"
    [[ -x "$root/runtime/$suite/install_$suite.sh" ]] || { echo "bundle missing $suite installer" >&2; exit 1; }
    [[ -x "$root/runtime/$suite/bin/$suite-run" ]] || { echo "bundle missing $suite executable wrapper" >&2; exit 1; }
    for script in check_host_env.sh prepare_runtime_tools.sh runtime_env.sh install_common.sh "prepare_runtime_$suite.sh"; do
        [[ -x "$root/runtime/$suite/scripts/$script" ]] || { echo "bundle missing $suite script $script" >&2; exit 1; }
    done
    for script in check_host_env.sh prepare_runtime_tools.sh; do
        cmp "scripts/$script" "$root/runtime/$suite/scripts/$script"
    done
    cmp scripts/install_common.sh "$root/runtime/$suite/scripts/install_common.sh"
    cmp "scripts/suites/$suite/prepare_runtime_$suite.sh" "$root/runtime/$suite/scripts/prepare_runtime_$suite.sh"
done
[[ ! -f "$root/conf/config.yaml" ]] || { echo 'bundle must not ship conf/config.yaml' >&2; exit 1; }
python3 - "$root" "${RUNTIME_APPS[@]}" <<'PYCODE'
from pathlib import Path
import sys
root=Path(sys.argv[1])
for kind in sys.argv[2:]:
 p=root/'runtime'/kind/'conf'/(kind+'.env')
 if p.exists():
  p.write_text(p.read_text().replace('@PREFIX@',str(root/'runtime'/kind)))
PYCODE
# 只检查本次解压的包，避免读取宿主上已有安装的配置。
unset BIOBOX_PREFIX
for set in "${BB_INSTALL_CHECK_SETS[@]}"; do
    [[ -n "$set" ]] || continue
    "$root/bioBox" resource status "$set" </dev/null > "$stage/status.json" 2> "$stage/status.err" || {
        echo "$set: resource status failed" >&2; exit 1
    }
    summary_rc=0
    "$root/bioBox" resource --root "$root" status "$set" --summary \
        </dev/null > "$stage/summary.txt" 2> "$stage/summary.err" || summary_rc=$?
    [[ $summary_rc -eq 3 ]] || { echo "$set: expected summary exit 3, got $summary_rc" >&2; exit 1; }
    [[ ! -s "$stage/status.err" && ! -s "$stage/summary.err" ]] || { echo "$set: unexpected status diagnostics" >&2; exit 1; }
    python3 - "$stage" "$set" <<'PYCODE'
import json, sys
from pathlib import Path

stage, name = Path(sys.argv[1]), sys.argv[2]
status = json.loads((stage / "status.json").read_text())
summary = (stage / "summary.txt").read_text()
missing = status.get("missing")
if status.get("set") != name or status.get("state") != "download_disabled":
    sys.exit(f"{name}: unexpected resource set or download state")
if not isinstance(missing, list) or not missing:
    sys.exit(f"{name}: expected a nonempty list of missing files")
sources = status.get("missing_sources", [])
if status.get("can_prepare") is not False or not status.get("guidance"):
    sys.exit(f"{name}: disabled downloads must block preparation and report guidance")
if len(set(missing)) != len(missing) or not isinstance(sources, list) or \
        len(set(sources)) != len(sources) or not set(sources).issubset(missing):
    sys.exit(f"{name}: inconsistent missing files or missing sources")
if summary != status.get("message", "") + "\n" or summary.count("\n") != 1 or not summary.startswith(name + " "):
    sys.exit(f"{name}: installation summary differs from JSON status")
if f"缺少 {len(missing)} 项资源" not in summary or "下载已关闭" not in summary:
    sys.exit(f"{name}: incorrect missing count or download state")
if (sources and f"其中 {len(sources)} 项没有有效来源" not in summary) or (not sources and "没有有效来源" in summary):
    sys.exit(f"{name}: summary disagrees with missing sources")
token = status.get("confirmation_token")
if not token:
    sys.exit(f"{name}: missing confirmation token in JSON")
if token in summary or "confirmation_token" in summary:
    sys.exit(f"{name}: unredacted confirmation token in summary")
if "/" in summary or any(Path(p).name in summary for p in missing):
    sys.exit(f"{name}: unredacted file information in summary")
print(f"[bundle-resource-smoke] {name} missing={len(missing)} missing_sources={len(sources)} can_prepare=false")
if sources:
    print(f"::warning::{name} 默认清单有 {len(sources)} 项缺少有效来源，空目录下整组无法下载。")
PYCODE
    if "$root/bioBox" resource prepare "$set" > "$stage/prepare.out" 2> "$stage/prepare.err" </dev/null; then
        echo 'missing offline weights unexpectedly prepared' >&2; exit 1
    fi
    if "$root/bioBox" resource verify "$set" > "$stage/verify.out" 2> "$stage/verify.err" </dev/null; then
        echo 'uninstalled runtime unexpectedly verified' >&2; exit 1
    fi
    python3 - "$stage/verify.err" <<'PYCODE'
import sys
assert 'Python was not started' in open(sys.argv[1]).read()
PYCODE
    echo "[bundle-resource-smoke] $set status=download_disabled, summary=redacted (exit 3); missing resources/uninstalled runtime refused before Python"
done
[[ -f "$root/conf/config.yaml" ]] || { echo 'resource command did not generate conf/config.yaml' >&2; exit 1; }
