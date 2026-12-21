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
[[ -f "$root/example_datas/README.md" ]] || { echo 'release zip missing example_datas' >&2; exit 1; }
for script in bioBox check_host_env.sh prepare_runtime_tools.sh install_bioBox.sh example_datas/bbcall.sh; do
    [[ -x "$root/$script" ]] || { echo "release zip missing executable $script" >&2; exit 1; }
done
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
for suite in protenix pxdesign; do
    [[ -x "$root/runtime/$suite/install_$suite.sh" ]] || { echo "release zip missing $suite installer" >&2; exit 1; }
    for script in check_host_env.sh prepare_runtime_tools.sh install_common.sh "prepare_runtime_$suite.sh"; do
        [[ -x "$root/runtime/$suite/scripts/$script" ]] || { echo "release zip missing $suite script $script" >&2; exit 1; }
    done
done
[[ ! -f "$root/conf/config.yaml" ]] || { echo 'release zip must not ship conf/config.yaml' >&2; exit 1; }
python3 - "$root" <<'PYCODE'
from pathlib import Path
import sys
root=Path(sys.argv[1])
for kind in ['protenix','pxdesign']:
 p=root/'runtime'/kind/'conf'/(kind+'.env')
 if p.exists():
  p.write_text(p.read_text().replace('@PREFIX@',str(root/'runtime'/kind)))
PYCODE
# 只检查本次解压的包，避免读取宿主上已有安装的配置。
unset BIOBOX_PREFIX PROTENIX_ENV_FILE PXDESIGN_ENV_FILE
for set in protenix.v1 pxdesign.preview; do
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
if summary != status.get("message", "") + "\n" or summary.count("\n") != 1 or not summary.startswith(name + " "):
    sys.exit(f"{name}: installation summary differs from JSON status")
if f"缺少 {len(missing)} 项资源" not in summary or "下载已关闭" not in summary:
    sys.exit(f"{name}: incorrect missing count or download state")
token = status.get("confirmation_token")
if not token:
    sys.exit(f"{name}: missing confirmation token in JSON")
if token in summary or "confirmation_token" in summary:
    sys.exit(f"{name}: unredacted confirmation token in summary")
if "/" in summary or any(Path(p).name in summary for p in missing):
    sys.exit(f"{name}: unredacted file information in summary")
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
