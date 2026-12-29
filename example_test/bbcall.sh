#!/bin/bash

set -euo pipefail

PROTOCOL_VERSION="2026-07-28"
proto=jsonrpc
if [[ "${1:-}" == "--proto" ]]; then
  proto="${2:-}"
  [[ "$proto" == jsonrpc || "$proto" == mcp ]] || { echo 'expected --proto jsonrpc|mcp' >&2; exit 1; }
  shift 2
fi
if [[ $# -lt 1 ]]; then
  cat <<'EOF' >&2
用法:
  bbcall.sh --check    # 匿名检查本机 JSON-RPC，只输出检查结论
  bbcall.sh [--proto jsonrpc|mcp] <method> [arguments-json | @file.json | @-]
  bbcall.sh [--proto jsonrpc|mcp] --upload <file>    # 即 file.upload {name, content: base64(file)}
  bbcall.sh --proto mcp tools/list
环境变量:
  BIOBOX_HOST (缺省 127.0.0.1)  BIOBOX_JSONRPC_PORT (17168)  BIOBOX_MCP_PORT (17169)
  BIOBOX_TOKEN  Bearer 凭证（JWT 或 ptxk_ API key），Public 方法可不带
输出: content[0].text 原文（test 为纯文本，tools/list 输出 result）。
退出码: 0 成功, 2 业务错误(isError=true), 1 参数/协议/网络错误。
EOF
  exit 1
fi

upload=""
if [[ "$1" == tools/list && ( "$proto" != mcp || $# != 1 ) ]]; then
  echo '方法目录请用 bbcall.sh --proto mcp tools/list' >&2
  exit 1
fi
if [[ $# -gt 2 || ( "$1" == --upload && -z "${2:-}" ) ]]; then
  echo '请传入一个参数对象或一个文件路径' >&2
  exit 1
fi
if [[ "$1" == "--upload" ]]; then
  upload="$2"
  if [[ ! -r "$upload" || -d "$upload" ]]; then
    printf '无法读取上传文件 %s\n' "$upload" >&2
    exit 1
  fi
  method="file.upload"
else
  method="$1"
fi

# 只接受一个参数对象，避免把空输入或多段 JSON 当作一次请求。
build_body() {
  if [[ "$method" == "tools/list" ]]; then
    jq -nc '{jsonrpc:"2.0", id:1, method:"tools/list", params:{}}'
    return
  fi
  if [[ -n "$upload" ]]; then
    base64 < "$upload" | tr -d '\r\n' |
      jq -Rsc --arg name "${upload##*/}" '{name:$name, content:.}'
  elif [[ $# -ge 2 && "$2" == @* ]]; then
    cat -- "${2#@}"
  elif [[ $# == 1 ]]; then
    printf '%s\n' '{}'
  else
    printf '%s\n' "$2"
  fi | jq -cs --arg method "$method" '
    if length == 1 and (.[0] | type) == "object" then
      {jsonrpc:"2.0", id:1, method:"tools/call", params:{name:$method, arguments:.[0]}}
    else error("arguments 必须是一个 JSON 对象") end'
}

# 自检只调用本机公开方法。禁用 curl 配置和代理，不回显响应或错误正文。
if [[ "$method" == --check ]]; then
  [[ "$proto" == jsonrpc && $# == 1 ]] || { echo "usage: bbcall.sh --check" >&2; exit 2; }
  unset BIOBOX_TOKEN
  method=test
  port="${BIOBOX_JSONRPC_PORT:-17168}"
  [[ "$port" =~ ^[1-9][0-9]{0,4}$ && "$port" -le 65535 ]] || { echo "invalid local port" >&2; exit 2; }
  if build_body test '{}' | curl -q --noproxy '*' -sf --max-time 5 \
      -H 'Content-Type: application/json' --data-binary @- "http://127.0.0.1:$port/" |
      jq -e '.id == 1 and .error == null and .result.isError == false and
             .result.content[0].text == "this is test method, request is success"' >/dev/null 2>&1; then
    echo 'JSON-RPC test OK'
    exit 0
  fi
  echo 'JSON-RPC test failed' >&2
  exit 1
fi

headers=("Content-Type: application/json")
if [[ -n "${BIOBOX_TOKEN:-}" ]]; then
  headers+=("Authorization: Bearer ${BIOBOX_TOKEN}")
fi
host="${BIOBOX_HOST:-127.0.0.1}"
if [[ "$proto" == "mcp" ]]; then
  port="${BIOBOX_MCP_PORT:-17169}"
  rpc_method=tools/call
  [[ "$method" == "tools/list" ]] && rpc_method=tools/list
  headers+=("Accept: application/json, text/event-stream" "Mcp-Protocol-Version: ${PROTOCOL_VERSION}" "Mcp-Method: ${rpc_method}")
  [[ "$method" != "tools/list" ]] && headers+=("Mcp-Name: ${method}")
  meta=$(jq -nc --arg v "$PROTOCOL_VERSION" '{"io.modelcontextprotocol/protocolVersion":$v,
    "io.modelcontextprotocol/clientInfo":{name:"bioBox-example-test",version:"1.0.0"},
    "io.modelcontextprotocol/clientCapabilities":{extensions:{}}}')
  body() { build_body "$@" | jq -c --argjson meta "$meta" '.params._meta = $meta'; }
else
  port="${BIOBOX_JSONRPC_PORT:-17168}"
  body() { build_body "$@"; }
fi

# 组包失败时不发请求。请求头和正文均不进入 curl 的命令行参数。
request=$(body "$@") || exit 1
if ! response=$(printf '%s\n' "${headers[@]}" | curl -q -sS --fail-with-body --max-time 120 \
    -H @- --data-binary @/dev/fd/3 "http://${host}:${port}/" 3<<<"$request"); then
  exit 1
fi
# MCP 可能以 SSE 返回：取最后一条 data: 行。
if [[ "$proto" == mcp && $'\n'"$response" == *$'\ndata: '* ]]; then
  response=$(grep '^data: ' <<<"$response" | tail -n1 | cut -c7-)
fi
if jq -e '.error != null' >/dev/null <<<"$response"; then
  echo "protocol error: $(jq -c .error <<<"$response")" >&2
  exit 1
fi
if [[ "$method" == "tools/list" ]]; then
  jq -ce '.result | select(.tools | type == "array")' <<<"$response" || exit 1
  exit 0
fi
if ! jq -e '(.result.isError | type) == "boolean" and (.result.content[0].text | type) == "string"' >/dev/null <<<"$response"; then
  echo 'invalid tools/call response' >&2
  exit 1
fi
jq -r '.result.content[0].text' <<<"$response"
if [[ "$(jq -r '.result.isError' <<<"$response")" == "true" ]]; then
  exit 2
fi
