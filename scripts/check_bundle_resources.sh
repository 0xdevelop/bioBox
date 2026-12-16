#!/usr/bin/env bash

set -euo pipefail
archive="$1"
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "${repo_root}"
mkdir -p tmp
stage=$(mktemp -d tmp/bundle-resource-smoke.XXXXXX)
trap 'rm -rf "$stage"' EXIT
unzip -q "$archive" -d "$stage"
root="$(cd "$stage/bioBox" && pwd)"
[[ -f "$root/example_test/README.md" ]] || { echo 'release zip missing example_test' >&2; exit 1; }
for script in bioBox check_host_env.sh prepare_runtime_tools.sh install_bioBox.sh example_test/bbcall.sh; do
    [[ -x "$root/$script" ]] || { echo "release zip missing executable $script" >&2; exit 1; }
done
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
for set in protenix.v1 pxdesign.preview; do
    "$root/bioBox" resource status "$set" > "$stage/status.json" </dev/null
    python3 - "$stage/status.json" <<'PYCODE'
import json,sys
assert json.load(open(sys.argv[1]))['state']=='download_disabled'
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
    echo "[bundle-resource-smoke] $set status=download_disabled; missing resources/uninstalled runtime refused before Python"
done
[[ -f "$root/conf/config.yaml" ]] || { echo 'resource command did not generate conf/config.yaml' >&2; exit 1; }
