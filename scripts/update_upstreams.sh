#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
source scripts/repo_src_defaults.sh

bb_sync_fail() { echo "[upstreams] $*" >&2; exit 1; }

# latest 只在显式同步时取默认分支；精确标签优先取 annotated tag 解引用后的提交。
bb_sync_resolve() {
  local url="$1" ref="$2" tag="refs/tags/$2"
  if [[ "$ref" == latest ]]; then
    git ls-remote --exit-code "$url" HEAD | awk '$2=="HEAD" {print $1}'
  elif [[ "$ref" =~ ^[0-9a-fA-F]{40}$ ]]; then
    printf '%s\n' "$ref" | tr 'A-F' 'a-f'
  else
    git ls-remote --exit-code "$url" "$tag" "$tag^{}" |
      awk -v tag="$tag" '$2==tag {base=$1} $2==tag"^{}" {peeled=$1} END {print peeled ? peeled : base}'
  fi
}

bb_sync_clean() {
  local path="$1" changes
  changes=$(git -C "$path" status --porcelain --untracked-files=normal)
  [[ -z "$changes" ]] || bb_sync_fail "local changes in $path"
}

bb_sync_safe_url() {
  printf '%s' "$1" | sed -E 's#(https?://)[^/@]+@#\1#'
}

bb_sync_preview_review_paths() {
  local suite="$1" path="$2" old="$3" next="$4"
  local owner source_file old_exists next_exists status
  if ! git -C "$path" cat-file -e "$old^{commit}" 2>/dev/null ||
    ! git -C "$path" cat-file -e "$next^{commit}" 2>/dev/null; then
    for row in "${BB_SOURCE_REVIEW_FILES[@]}"; do
      read -r owner source_file <<< "$row"
      [[ "$owner" == "$suite" ]] || continue
      printf '[upstreams] review-path suite=%s path=%s status=unverified\n' "$suite" "$source_file"
    done
    return 0
  fi
  for row in "${BB_SOURCE_REVIEW_FILES[@]}"; do
    read -r owner source_file <<< "$row"
    [[ "$owner" == "$suite" ]] || continue
    old_exists=0
    next_exists=0
    git -C "$path" cat-file -e "$old:$source_file" 2>/dev/null && old_exists=1
    git -C "$path" cat-file -e "$next:$source_file" 2>/dev/null && next_exists=1
    if [[ ${old_exists} -eq 0 && ${next_exists} -eq 0 ]]; then
      status=missing
    elif [[ ${old_exists} -eq 0 ]]; then
      status=added
    elif [[ ${next_exists} -eq 0 ]]; then
      status=removed
    elif git -C "$path" diff --quiet "$old" "$next" -- "$source_file"; then
      status=unchanged
    else
      status=changed
    fi
    printf '[upstreams] review-path suite=%s path=%s status=%s\n' "$suite" "$source_file" "$status"
  done
}

bb_sync_preview_source() {
  local suite="$1" path="$2" ref="$3" url="$4" old="$5" next="$6"
  printf '[upstreams] source suite=%s repository=%s configured_ref=%s\n' \
    "$suite" "$(bb_sync_safe_url "$url")" "$ref"
  printf '[upstreams] gitlink current=%s candidate=%s\n' "$old" "$next"
  if [[ "$old" == "$next" ]]; then
    echo '[upstreams] source-diff status=unchanged'
    bb_sync_preview_review_paths "$suite" "$path" "$old" "$next"
    return 0
  fi
  if ! git -C "$path" cat-file -e "$next^{commit}" 2>/dev/null; then
    echo '[upstreams] source-diff status=unverified candidate-commit-not-local'
    bb_sync_preview_review_paths "$suite" "$path" "$old" "$next"
    return 0
  fi
  echo '[upstreams] source-diff status=available'
  git -C "$path" diff --shortstat "$old" "$next" | sed 's/^/[upstreams] source-diff-stat /'
  bb_sync_preview_review_paths "$suite" "$path" "$old" "$next"
}

bb_sync_preview_resource_materials() {
  local file state blob
  echo '[upstreams] bioBox-resource-materials source=main-working-tree'
  for file in "${BB_RESOURCE_REVIEW_FILES[@]}"; do
    if [[ ! -f "$file" ]]; then
      printf '[upstreams] resource-material path=%s status=missing\n' "$file"
      continue
    fi
    state=unchanged
    if ! git diff --quiet HEAD -- "$file" || ! git diff --cached --quiet -- "$file"; then
      state=locally-modified
    fi
    blob=$(git hash-object "$file")
    printf '[upstreams] resource-material path=%s status=%s git_blob=%s\n' "$file" "$state" "$blob"
  done
  echo '[upstreams] resource-materials are not changed by upstream sync; review and commit them separately'
}

case "${1:-}" in
  --help|-h) echo 'Usage: scripts/update_upstreams.sh [--dry-run]'; exit 0 ;;
  --dry-run|'') ;;
  *) bb_sync_fail 'expected --dry-run or no arguments' ;;
esac
[[ $# -le 1 ]] || bb_sync_fail 'too many arguments'
git diff --quiet HEAD -- .gitmodules || bb_sync_fail 'commit .gitmodules changes before syncing'
head=$(git rev-parse HEAD)
mkdir -p tmp
work=$(mktemp -d "$ROOT/tmp/upstreams.XXXXXX")
trap 'rm -rf "$work"' EXIT
template=bb_build/pre_build_config_template.yaml
cp "$template" "$work/template"
go run scripts/gen_pre_build_config.go -sources > "$work/products"

# 两个目标均能解析后再切换，保留本地工作树、暂存区及未提交的 gitlink。
while IFS=$'\t' read -r suite path ref; do
  url=$(bb_source_url "$head" "$path")
  old=$(bb_source_gitlink "$head" "$path")
  [[ "$(git rev-parse ":$path")" == "$old" ]] || bb_sync_fail "staged gitlink: $path"
  next=$(bb_sync_resolve "$url" "$ref") || bb_sync_fail "cannot resolve $suite $ref"
  [[ "$next" =~ ^[0-9a-f]{40}$ ]] || bb_sync_fail "invalid commit for $suite $ref"
  if [[ -e "$path/.git" ]]; then
    bb_sync_clean "$path"
    current=$(git -C "$path" rev-parse HEAD)
    [[ "$current" == "$old" || "$current" == "$next" ]] || bb_sync_fail "uncommitted checkout: $path $current"
  fi
  printf '%s %s  %s -> %s\n' "$suite" "$ref" "$old" "$next"
  if [[ "${1:-}" == --dry-run ]]; then
    bb_sync_preview_source "$suite" "$path" "$ref" "$url" "$old" "$next"
  fi
  if [[ "${1:-}" == --dry-run && "$ref" =~ ^[0-9a-fA-F]{40}$ ]]; then
    if [[ ! -e "$path/.git" ]] || ! git -C "$path" cat-file -e "$next^{commit}" 2>/dev/null; then
      echo "$suite SHA not available locally; fetch and validation deferred until sync"
    fi
  fi
  if [[ "$old" != "$next" ]]; then
    echo "[upstreams] $suite source changed: review dependencies and run bash scripts/gen_pre_build_config.sh locks after sync"
  fi
  printf '%s\t%s\t%s\t%s\n' "$suite" "$path" "$old" "$next" >> "$work/plan"
done < "$work/products"
generated=(gen_pre_build_config_linux_amd64.yaml gen_pre_build_config_linux_arm64.yaml gen_runtime_versions.env)
for file in "${generated[@]}"; do
  cp "bb_build/$file" "$work/$file.before"
done
for arch in amd64 arm64; do
  go run scripts/gen_pre_build_config.go -target "linux_$arch" -output "$work/gen_pre_build_config_linux_$arch.yaml" > /dev/null
done
for file in "${generated[@]}"; do
  if ! cmp -s "bb_build/$file" "$work/$file"; then
    git diff --quiet HEAD -- "bb_build/$file" || bb_sync_fail "locally modified: bb_build/$file"
    echo "[upstreams] generated-config path=$file status=changed"
    diff -u --label "generated/$file" --label "current/$file" "$work/$file" "bb_build/$file" |
      sed -n '1,120p' || true
  else
    echo "[upstreams] generated-config path=$file status=unchanged"
  fi
done
if [[ "${1:-}" == --dry-run ]]; then
  bb_sync_preview_resource_materials
  exit 0
fi

while IFS=$'\t' read -r suite path old next; do
  if [[ ! -e "$path/.git" ]]; then
    git submodule update --init --checkout --depth 1 -- "$path"
  fi
  if ! git -C "$path" cat-file -e "$next^{commit}" 2>/dev/null; then
    git -C "$path" fetch --no-tags --depth 1 "$(bb_source_url "$head" "$path")" "$next"
  fi
  [[ "$(git -C "$path" cat-file -t "$next")" == commit ]] || bb_sync_fail "$suite requires a commit"
  git -C "$path" cat-file -e "$next:setup.py" || bb_sync_fail "missing $suite setup.py"
  for row in "${BB_SOURCE_EXAMPLES[@]}"; do
    read -r owner example name <<< "$row"
    [[ "$owner" != "$suite" ]] || git -C "$path" cat-file -e "$next:$example" ||
      bb_sync_fail "missing $suite example $example"
  done
done < "$work/plan"

# 网络访问期间父仓库或目标配置可能已被其他进程改动。
[[ "$(git rev-parse HEAD)" == "$head" ]] || bb_sync_fail 'parent commit changed during sync'
cmp -s "$template" "$work/template" || bb_sync_fail 'source template changed during sync'
for file in "${generated[@]}"; do
  cmp -s "$work/$file.before" "bb_build/$file" || bb_sync_fail "configuration changed during sync: $file"
done
while IFS=$'\t' read -r suite path old next; do
  [[ "$(git rev-parse ":$path")" == "$old" ]] || bb_sync_fail "gitlink changed during sync: $path"
  [[ "$(git -C "$path" rev-parse HEAD)" != "$next" ]] || continue
  bb_sync_clean "$path"
  bb_source_check_checkout "$path" "$old"
  git -C "$path" checkout --detach "$next"
done < "$work/plan"
for file in "${generated[@]}"; do
  cmp -s "$work/$file" "bb_build/$file" || mv "$work/$file" "bb_build/$file"
done
echo 'Review git status and commit any changed configuration and submodule pointers together.'
