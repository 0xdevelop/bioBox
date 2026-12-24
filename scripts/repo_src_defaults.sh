#!/bin/bash

REPO_PROTENIX_SRC="${ROOT}/build_srcs/protenix"
REPO_PXDESIGN_SRC="${ROOT}/build_srcs/pxdesign"

# 示例清单。每行依次为套件名、子模块内路径、example_datas 内文件名。
BB_SOURCE_EXAMPLES=(
  'protenix examples/input.json test_data_protenix.json'
  'pxdesign examples/5o45.cif 5o45.cif'
)

# 同步预览中需要复核的上游源码路径。它们分别覆盖资源下载、必需文件
# 声明或运行入口，不代表完整科学功能范围。
BB_SOURCE_REVIEW_FILES=(
  'protenix runner/inference.py'
  'protenix runner/batch_inference.py'
  'protenix configs/configs_data.py'
  'protenix protenix/web_service/dependency_url.py'
  'protenix protenix/web_service/colab_request_parser.py'
  'pxdesign download_tool_weights.sh'
  'pxdesign pxdesign/utils/pipeline.py'
  'pxdesign pxdesign/utils/infer.py'
  'pxdesign pxdesign/runner/pipeline.py'
  'pxdesign pxdesign/runner/cli.py'
  'pxdesign pxdesign/configs/configs_infer.py'
  'pxdesign pxdesign/configs/configs_data.py'
)

# 上游同步不自动改这些 bioBox 自有声明与校验材料。预览明确列出其本地
# 状态，避免把上游源码变化误报成默认资源清单已经同步。
BB_RESOURCE_REVIEW_FILES=(
  'bb_config/default_resources.go'
  'bb_runtime_resource/contract.go'
  'bb_runtime_resource/installed.go'
  'scripts/check_host_env.sh'
  'scripts/prepare_runtime_tools.sh'
  'scripts/suites/protenix/prepare_runtime_protenix.sh'
  'scripts/suites/pxdesign/prepare_runtime_pxdesign.sh'
)

# 按路径查 .gitmodules，兼容子模块名称与检出目录不同的仓库。
bb_source_url() {
  local rev="$1" path="$2" key
  key=$(git -C "$ROOT" config --blob "$rev:.gitmodules" --get-regexp '^submodule\..*\.path$' |
    awk -v p="$path" '$2 == p {print $1}') || return 1
  [[ -n "$key" ]] || { echo "missing submodule mapping: $path" >&2; return 1; }
  git -C "$ROOT" config --blob "$rev:.gitmodules" --get "${key%.path}.url"
}

bb_source_gitlink() {
  local rev="$1" path="$2" sha
  sha=$(git -C "$ROOT" ls-tree "$rev" -- "$path" | awk '$1 == "160000" && $2 == "commit" {print $3}') || return 1
  [[ -n "$sha" ]] || { echo "missing gitlink: $rev $path" >&2; return 1; }
  printf '%s\n' "$sha"
}

# 检查子模块自身的提交，禁止 Git 沿空目录向上找到主仓。
bb_source_check_checkout() {
  local path="$1" sha="$2" actual
  [[ -e "$ROOT/$path/.git" ]] || { echo "submodule not initialized: $path" >&2; return 1; }
  actual=$(git -C "$ROOT/$path" rev-parse --verify HEAD) || return 1
  [[ "$actual" == "$sha" ]] || {
    echo "$path HEAD=$actual differs from gitlink=$sha" >&2
    return 1
  }
}

# 本机包允许未检出子模块，正式包从同次打包的归档读取并核对原始 Git blob。
bb_source_stage_examples() {
  local bundle="$1" rev="$2" mode="$3" dest="$1/example_datas"
  local row suite path file src sha url repo link out
  mkdir -p "$dest/files"
  (cd "$ROOT/example_test" && git ls-files -z -- . | tar -cf - --null -T -) |
    tar -xf - -C "$dest"
  [[ -s "$dest/README.md" && -x "$dest/bbcall.sh" ]] || { echo "missing bioBox examples" >&2; return 1; }
  {
    echo '# bioBox 示例来源'
    echo
    echo "bioBox 基准提交 ${rev}。使用说明和调用脚本见 [README.md](README.md)。"
    echo
    echo '| 交付文件 | 仓库、提交和原始路径 | 字节数 |'
    echo '| --- | --- | ---: |'
    for row in "${BB_SOURCE_EXAMPLES[@]}"; do
      read -r suite path file <<< "$row"
      [[ "$file" != */* && "$file" != .* && -n "$file" ]] || { echo "invalid example filename: $file" >&2; return 1; }
      src="build_srcs/$suite"
      sha=$(bb_source_gitlink "$rev" "$src") || return 1
      url=$(bb_source_url "$rev" "$src") || return 1
      case "$url" in
        git@github.com:*|https://github.com/*)
          repo="${url#git@github.com:}"
          repo="${repo#https://github.com/}"
          repo="${repo%.git}"
          link="[$repo@$sha/$path](https://github.com/$repo/blob/$sha/$path)"
          ;;
        *) link="$src@$sha/$path" ;;
      esac
      if [[ "$mode" == local && ! -e "$ROOT/$src/.git" ]]; then
        printf '| %s（未检出，仅列来源） | %s | — |\n' "$file" "$link"
        continue
      fi
      bb_source_check_checkout "$src" "$sha" || return 1
      out="$dest/files/$file"
      [[ ! -e "$out" ]] || { echo "duplicate example: $file" >&2; return 1; }
      if [[ "$mode" == pack ]]; then
        cp "$bundle/runtime/$suite/$path" "$out" || return 1
        git -C "$ROOT/$src" cat-file blob "$sha:$path" | cmp - "$out" || return 1
      else
        git -C "$ROOT/$src" cat-file blob "$sha:$path" > "$out" || return 1
      fi
      printf '| [%s](files/%s) | %s | %s |\n' "$file" "$file" "$link" "$(wc -c < "$out" | tr -d ' ')"
    done
  } > "$dest/INDEX.md"
}
