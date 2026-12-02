#!/bin/bash
# Poll the current GitHub Release assets (not Actions artifacts) until both
# public API and SDK zips are listed, then download them into a fresh directory.
# This wait exists to absorb GitHub/CDN visibility delay.
set -euo pipefail

if [ "$#" -ne 3 ]; then
  echo "usage: $0 <tag> <version> <out-dir>" >&2
  exit 1
fi

tag=$1
version=$2
out=$3

if [ -z "${GITHUB_TOKEN:-}" ] || [ -z "${GITHUB_REPOSITORY:-}" ]; then
  echo "GITHUB_TOKEN and GITHUB_REPOSITORY are required" >&2
  exit 1
fi

amd="bioBox_linux_amd64_release_${version}.zip"
arm="bioBox_linux_arm64_release_${version}.zip"
sdk_server_amd="bioBox_sdk_server_linux_amd64_release_${version}.zip"
sdk_server_arm="bioBox_sdk_server_linux_arm64_release_${version}.zip"
sdk_client_amd="bioBox_sdk_client_linux_amd64_release_${version}.zip"
sdk_client_arm="bioBox_sdk_client_linux_arm64_release_${version}.zip"
api="https://api.github.com/repos/${GITHUB_REPOSITORY}/releases/tags/${tag}"

rm -rf "${out}"
mkdir -p "${out}"

python3 - "${amd}" "${arm}" "${sdk_server_amd}" "${sdk_server_arm}" "${sdk_client_amd}" "${sdk_client_arm}" "${out}" "${api}" <<'PY'
import os, json, sys, time, urllib.request

amd, arm, sdk_server_amd, sdk_server_arm, sdk_client_amd, sdk_client_arm, out, api = sys.argv[1:]
token = os.environ["GITHUB_TOKEN"]
need = {amd, arm, sdk_server_amd, sdk_server_arm, sdk_client_amd, sdk_client_arm}
timeout_rounds = 180
sleep_s = 30


def api_request(url, accept, dest=None):
    req = urllib.request.Request(
        url,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": accept,
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "bioBox-release-assets",
        },
        method="GET",
    )
    with urllib.request.urlopen(req, timeout=120) as resp:
        data = resp.read()
        if dest:
            with open(dest, "wb") as f:
                f.write(data)
            return len(data)
        return data


for i in range(timeout_rounds):
    try:
        raw = api_request(api, "application/vnd.github+json")
    except Exception as e:
        print(f"[release-assets] list Release assets failed (try {i + 1}/{timeout_rounds}): {e}", flush=True)
        time.sleep(sleep_s)
        continue
    payload = json.loads(raw.decode())
    assets = [a for a in (payload.get("assets") or []) if a.get("state") == "uploaded" and int(a.get("size") or 0) > 0]
    got = {a["name"]: a for a in assets}
    if not need <= set(got):
        have = sorted(need & set(got))
        missing = sorted(need - set(got))
        print(f"[release-assets] waiting for Release assets; have={have} missing={missing}", flush=True)
        time.sleep(sleep_s)
        continue
    ok = True
    for name in sorted(need):
        a = got[name]
        dest = os.path.join(out, name)
        tmp = dest + ".part"
        try:
            size = api_request(a["url"], "application/octet-stream", tmp)
        except Exception as e:
            print(f"[release-assets] download {name} failed (try {i + 1}/{timeout_rounds}): {e}", flush=True)
            ok = False
            break
        want = int(a["size"])
        if size != want:
            print(f"[release-assets] download {name} size {size} != listed {want}", flush=True)
            ok = False
            break
        os.replace(tmp, dest)
        print(f"[release-assets] downloaded {name} ({size} bytes) from Release assets", flush=True)
    if ok:
        sys.exit(0)
    for name in need:
        part = os.path.join(out, name + ".part")
        if os.path.exists(part):
            os.remove(part)
        full = os.path.join(out, name)
        if os.path.exists(full):
            os.remove(full)
    time.sleep(sleep_s)

print("timed out waiting for sibling architecture Release assets", file=sys.stderr)
sys.exit(1)
PY
