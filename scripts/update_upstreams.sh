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
  if [[ "${1:-}" == --dry-run && "$ref" =~ ^[0-9a-fA-F]{40}$ ]]; then
    if [[ ! -e "$path/.git" ]] || ! git -C "$path" cat-file -e "$next^{commit}" 2>/dev/null; then
      echo "$suite SHA not available locally; fetch and validation deferred until sync"
    fi
  fi
  printf '%s\t%s\t%s\t%s\n' "$suite" "$path" "$old" "$next" >> "$work/plan"
done < "$work/products"
for arch in amd64 arm64; do
  file="gen_pre_build_config_linux_$arch.yaml"
  cp "bb_build/$file" "$work/$file.before"
  go run scripts/gen_pre_build_config.go -target "linux_$arch" -output "$work/$file" > /dev/null
  if ! cmp -s "bb_build/$file" "$work/$file"; then
    git diff --quiet HEAD -- "bb_build/$file" || bb_sync_fail "locally modified: bb_build/$file"
    echo "refresh bb_build/$file"
  fi
done
[[ "${1:-}" != --dry-run ]] || exit 0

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
for file in "$work"/*.yaml; do
  cmp -s "$file.before" "bb_build/${file##*/}" || bb_sync_fail "configuration changed during sync: ${file##*/}"
done
while IFS=$'\t' read -r suite path old next; do
  [[ "$(git rev-parse ":$path")" == "$old" ]] || bb_sync_fail "gitlink changed during sync: $path"
  [[ "$(git -C "$path" rev-parse HEAD)" != "$next" ]] || continue
  bb_sync_clean "$path"
  bb_source_check_checkout "$path" "$old"
  git -C "$path" checkout --detach "$next"
done < "$work/plan"
for file in "$work"/*.yaml; do
  cmp -s "$file" "bb_build/${file##*/}" || mv "$file" "bb_build/${file##*/}"
done
echo 'Review git status and commit any changed configuration and submodule pointers together.'
