#!/usr/bin/env bash

set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
mkdir -p "${ROOT}/tmp"
WORK="$(mktemp -d "${ROOT}/tmp/source-staging.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT
die() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
for app in protenix pxdesign; do
  (
    unset PROTENIX_SRC PROTENIX_SRC_MODE PXDESIGN_SRC PXDESIGN_SRC_MODE
    # 加载同一份函数定义，不执行宿主检测和安装。
    source "$ROOT/scripts/suites/$app/prepare_runtime_$app.sh"
    dir="${WORK}/${app}"
    mkdir -p "${dir}/outer/sources/component" "${dir}/stages"
    git -C "${dir}/outer" init -q
    printf 'outer-only\n' > "${dir}/outer/outer-marker"
    printf 'root setup\n' > "${dir}/outer/setup.py"
    printf 'fixture setup\n' > "${dir}/outer/sources/component/setup.py"
    printf 'source-only\n' > "${dir}/outer/sources/component/source-marker"
    git -C "${dir}/outer" add setup.py outer-marker sources/component/setup.py sources/component/source-marker
    git -C "${dir}/outer" -c user.name=fixture -c user.email=fixture@example.invalid commit -qm fixture
    SRC="${dir}/outer/sources/component"
    SRC_MODE=git
    SRC_SHA="$(git -C "${SRC}" rev-parse HEAD)"
    STAGE="${dir}/stages/git-subdirectory"
    stage_upstream_src
    [[ -f "${STAGE}/setup.py" && -f "${STAGE}/source-marker" && ! -e "${STAGE}/outer-marker" && ! -e "${STAGE}/sources" ]] || die "${app}: wrong Git subtree"
    SRC="${dir}/outer"
    STAGE="${dir}/stages/git-root"
    stage_upstream_src
    [[ -f "${STAGE}/outer-marker" && ! -e "${STAGE}/.git" ]] || die "${app}: Git root export failed"
    SRC="${dir}/outer/sources/component"
    SRC_MODE=copy
    STAGE="${dir}/stages/copy-inside-git"
    stage_upstream_src
    cmp "${SRC}/setup.py" "${STAGE}/setup.py"
    [[ ! -e "${STAGE}/outer-marker" ]] || die "${app}: copied outer repository"
    # The same packaged snapshot behaves identically outside a repository.
    mkdir -p "${dir}/outside"
    cp -a "${SRC}/." "${dir}/outside/"
    SRC="${dir}/outside"
    STAGE="${dir}/stages/copy-outside-git"
    stage_upstream_src
    diff -r "${dir}/stages/copy-inside-git" "${STAGE}"
    # Package resolver declares copy; explicit override declares its requested mode.
    ROOT="${dir}/package"
    mkdir -p "${ROOT}/src/${app}"
    printf 'setup\n' > "${ROOT}/src/${app}/setup.py"
    printf 'snapshot-sha\n' > "${ROOT}/src/SRC_SHA"
    unset SRC_SHA SRC_SHA_FILE
    resolve_src
    [[ "${SRC_MODE}" == copy && "${SRC}" == "${ROOT}/src/${app}" ]] || die "${app}: package not explicit copy"
    resolve_src_sha
    [[ "${SRC_SHA}" == snapshot-sha ]] || die "${app}: package SHA not used"
    upper="$(printf '%s' "${app}" | tr '[:lower:]' '[:upper:]')"
    export "${upper}_SRC=${dir}/outer/sources/component" "${upper}_SRC_MODE=git"
    unset SRC_SHA SRC_SHA_FILE
    resolve_src
    resolve_src_sha
    [[ "${SRC_MODE}" == git && "${SRC_SHA}" == "$(git -C "${SRC}" rev-parse HEAD)" ]] || die "${app}: explicit Git mode ignored"
    printf 'PASS %s: Git subtree, copy inside/outside repository, package SHA, explicit mode\n' "${app}"
  )
done

# 两个本地上游验证版本选择、保护未提交改动和无子模块的构建路径。只操作本次临时仓库。
bb_test_source_commit() {
  git -C "$1" -c user.name=fixture -c user.email=fixture@example.invalid commit -qam "$2"
}
bb_test_source_reject() {
  if bash scripts/update_upstreams.sh > "$WORK/rejected" 2>&1; then die "accepted $1"; fi
  grep -Fq "$1" "$WORK/rejected" || { cat "$WORK/rejected" >&2; die "expected $1"; }
  for app in protenix pxdesign; do
    bb_source_check_checkout "build_srcs/$app" "$(git rev-parse "HEAD:build_srcs/$app")"
  done
}
(
  mkdir -p "$WORK/consumer"/{scripts,example_test,bb_build,bb_config}
  cp "$ROOT/bb_config/config.go" "$WORK/consumer/bb_config/"
  source "$ROOT/bb_build/build_common.sh"
  cp "$ROOT"/{go.mod,go.sum} "$WORK/consumer/"
  cp "$ROOT"/scripts/{repo_src_defaults.sh,gen_pre_build_config.go,update_upstreams.sh} "$WORK/consumer/scripts/"
  cp "$ROOT"/bb_build/{pre_build_config_template,gen_pre_build_config_linux_amd64,gen_pre_build_config_linux_arm64}.yaml "$WORK/consumer/bb_build/"
  cp "$ROOT"/bb_build/{config.go,dependency_lock.go,gen_runtime_versions.env} "$WORK/consumer/bb_build/"
  # 现场可固定为任意标签或 SHA。临时仓库使用自己的版本候选。
  sed -E 's/^( +source_ref:).*/\1 latest/' "$ROOT/bb_build/pre_build_config_template.yaml" > "$WORK/consumer/bb_build/pre_build_config_template.yaml"
  ROOT="$WORK/consumer"
  cd "$ROOT"
  source scripts/repo_src_defaults.sh
  git init -q
  printf 'fixture\n' > example_test/README.md
  cp example_test/README.md example_test/bbcall.sh
  chmod +x example_test/bbcall.sh
  for app in protenix pxdesign; do
    upstream="$WORK/origin-$app"
    git init -q "$upstream"
    touch "$upstream/setup.py"
    for row in "${BB_SOURCE_EXAMPLES[@]}"; do
      read -r owner path file <<< "$row"
      [[ "$owner" == "$app" ]] || continue
      mkdir -p "$upstream/$(dirname "$path")"
      echo old > "$upstream/$path"
    done
    git -C "$upstream" add setup.py examples
    bb_test_source_commit "$upstream" old
    git -c protocol.file.allow=always submodule add -q --name "bb_sources/$app" "$upstream" "build_srcs/$app"
    echo new > "$upstream/setup.py"
    bb_test_source_commit "$upstream" new
    git -C "$upstream" -c user.name=fixture -c user.email=fixture@example.invalid tag -a fixture-v1 -m fixture
    echo latest > "$upstream/setup.py"
    bb_test_source_commit "$upstream" latest
  done
  git add bb_build bb_config example_test go.mod go.sum scripts
  bb_test_source_commit "$ROOT" locked
  rev=$(git rev-parse HEAD)
  (
    export BB_BUILD_HEAD=foreign BB_BUILD_COMMIT=foreign BB_BUILD_TIME=foreign BB_BUILD_DIRTY=1
    bb_build_read_metadata "$ROOT"
    [[ "$BB_BUILD_HEAD" == "$rev" && "$BB_BUILD_COMMIT" == "$rev" && "$BB_BUILD_DIRTY" == 0 &&
       "$BB_BUILD_TIME" != foreign ]] || die 'build metadata inherited from host'
    mv build_srcs withheld
    bb_build_read_metadata "$ROOT"
    [[ "$BB_BUILD_COMMIT" == "$rev-dirty" && "$BB_BUILD_DIRTY" == 1 ]] || die 'dirty checkout reported clean'
    printf 'PASS build metadata: host overrides ignored, clean and dirty checkouts distinguished\n'
  )
  bb_source_stage_examples "$WORK/local" "$rev" local
  grep -q '未检出' "$WORK/local/example_datas/INDEX.md" || die 'missing offline source note'
  mv withheld build_srcs
  template=bb_build/pre_build_config_template.yaml
  pinned=$(git -C "$WORK/origin-pxdesign" rev-parse HEAD~1)
  bb_test_pins() {
    awk -v ref="$1" '/source_ref:/ { $0="    source_ref: " (++n==1 ? "fixture-v1" : ref) } {print}' "$WORK/template" > "$template"
  }
  cp "$template" "$WORK/template"
  bash scripts/update_upstreams.sh --dry-run > "$WORK/preview"
  grep -Fq "$(git -C "$WORK/origin-protenix" rev-parse HEAD)" "$WORK/preview" || die 'latest must resolve HEAD'
  grep -Fq '[upstreams] source suite=protenix' "$WORK/preview" || die 'dry run must identify the Protenix source'
  grep -Fq '[upstreams] review-path suite=protenix path=runner/inference.py status=unverified' "$WORK/preview" || die 'dry run must report unverified source review paths'
  grep -Fq '[upstreams] generated-config path=gen_pre_build_config_linux_amd64.yaml status=' "$WORK/preview" || die 'dry run must report generated config status'
  grep -Fq '[upstreams] generated-config path=gen_runtime_versions.env status=' "$WORK/preview" || die 'dry run must report runtime tool versions'
  grep -Fq '[upstreams] resource-material path=bb_config/default_resources.go' "$WORK/preview" || die 'dry run must report bioBox resource materials'
  git diff --quiet HEAD -- build_srcs bb_build || die 'dry run changed consumer'
  bb_test_pins nonexistent-tag
  bb_test_source_reject 'cannot resolve pxdesign'
  bb_test_pins "$pinned"
  echo local > build_srcs/pxdesign/preserve.txt
  bb_test_source_reject 'local changes in build_srcs/pxdesign'
  mv build_srcs/pxdesign/preserve.txt "$WORK/preserved"
  cfg=bb_build/gen_pre_build_config_linux_arm64.yaml
  echo '# user edit' >> "$cfg"
  bb_test_source_reject "locally modified: $cfg"
  git show "HEAD:$cfg" > "$cfg"
  bash scripts/update_upstreams.sh > "$WORK/updated" 2>&1 || { cat "$WORK/updated" >&2; die 'update failed'; }
  bb_source_check_checkout build_srcs/protenix "$(git -C "$WORK/origin-protenix" rev-parse 'fixture-v1^{}')"
  bb_source_check_checkout build_srcs/pxdesign "$pinned"
  git diff --cached --quiet || die 'update staged files'
  for cfg in bb_build/gen_*.yaml; do grep -Fq "$pinned" "$cfg" || die 'generated config drift'; done
  if bb_source_stage_examples "$WORK/drift" "$rev" local 2>"$WORK/drift.log"; then die 'accepted uncommitted gitlink'; fi
  grep -q 'differs from gitlink' "$WORK/drift.log"
  echo 'PASS upstream sync: latest, annotated tag, SHA, offline index, drift and user files'

  # 仅在临时仓库模拟跨系列升级，两个架构都必须由同一个模板生成并导出。
  template=bb_build/pre_build_config_template.yaml
  sed -E 's/^(  uv_version:).*/\1 "0.99.97"/; s/^(  python_version:).*/\1 "3.99.98"/' "$template" > "$WORK/next"
  cp "$WORK/next" "$template"
  for arch in amd64 arm64; do
    cfg="bb_build/gen_pre_build_config_linux_$arch.yaml"
    if go run scripts/gen_pre_build_config.go -export "$cfg" > "$WORK/stale" 2>&1; then die "accepted stale $arch"; fi
    grep -Fq "$cfg" "$WORK/stale" || die "missing drift error for $arch"
    if [[ "$arch" == arm64 ]] && grep -Fq 'gen_runtime_versions.env' "$WORK/stale"; then die 'incorrectly reported current tool versions'; fi
    go run scripts/gen_pre_build_config.go -target "linux_$arch" >/dev/null
    go run scripts/gen_pre_build_config.go -export "$cfg" > "$WORK/export"
    source "$WORK/export"
    [[ "$BB_HOST_UV_PIN" == 0.99.97 && "$BB_HOST_PYTHON_PIN" == 3.99.98 && "$HOST_PYTHON_ANCHOR" == 3.99 ]] || die "tool pins for $arch"
    [[ "$PRODUCT_PROTENIX_PRODUCT_PYTHON" == 3.99 && "$PRODUCT_PXDESIGN_PRODUCT_PYTHON" == 3.99 ]] || die "product Python for $arch"
  done
  echo 'uv_version=latest' >> bb_build/gen_runtime_versions.env
  if go run scripts/gen_pre_build_config.go -validate "$cfg" > "$WORK/stale" 2>&1; then die 'accepted edited runtime tool versions'; fi
  grep -Fq 'gen_runtime_versions.env 的工具版本与模板不符' "$WORK/stale" || die 'missing drift error for host checks'
  if grep -Fq "$cfg" "$WORK/stale"; then die 'incorrectly reported current target'; fi
  echo 'PASS tool pins: template upgrade, both architectures, both products and stale outputs'
)
