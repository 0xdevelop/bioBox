#!/bin/bash

# 按 bb_runtime_resource 的字面量约定读取配置。调用方只列出本步骤允许赋值的键。
bb_runtime_load_env() {
  local file="$1" line key value number=0
  local assignment='^[[:space:]]*(export[[:blank:]]+)?([A-Za-z_][A-Za-z_0-9]*)[[:blank:]]*=[[:blank:]]*'
  local literal="([^[:space:]#;|&<>()'\"]*|'[^']*'|\"[^\"]*\")[[:space:]]*$"
  shift
  while IFS= read -r line || [[ -n "$line" ]]; do
    number=$((number+1))
    line=${line%$'\r'}
    [[ "$line" =~ ^[[:space:]]*($|#) ]] && continue
    if [[ "$line" == *'$'* || "$line" == *'`'* || "$line" == *'\'* || "$line" == *$'\r'* || ! "$line" =~ $assignment$literal ]]; then
      printf '套件配置第 %d 行只允许字面量赋值，请检查引号或 Shell 表达式。\n' "$number" >&2
      return 1
    fi
    key="${BASH_REMATCH[2]}"
    value="${BASH_REMATCH[3]}"
    [[ " $* " == *" $key "* ]] || continue
    case "$value" in
      \"*\"|\'*\') value="${value:1:${#value}-2}" ;;
    esac
    printf -v "$key" '%s' "$value" || return 1
    if [[ -n "${BASH_REMATCH[1]:-}" ]]; then export "$key"; fi
  done < "$file"
}
