#!/bin/bash
# bioBox 统一调用客户端（curl + jq）。
#
# 用法:
#   bbcall.sh [--proto jsonrpc|mcp] <method> [arguments-json | @file.json]
#   bbcall.sh [--proto jsonrpc|mcp] --upload <file>    # 即 file.upload {name, content: base64(file)}
#   bbcall.sh [--proto jsonrpc|mcp] tools/list
# 环境变量:
#   BIOBOX_HOST (缺省 127.0.0.1)  BIOBOX_JSONRPC_PORT (17168)  BIOBOX_MCP_PORT (17169)
#   BIOBOX_TOKEN  Bearer 凭证（JWT 或 ptxk_ API key），Public 方法可不带
# 输出: content[0].text 的 JSON（tools/list 输出 result）。
# 退出码: 0 成功, 2 业务错误(isError=true), 1 协议/网络错误。
set -euo pipefail

PROTOCOL_VERSION="2026-07-28"
proto=jsonrpc
if [[ "${1:-}" == "--proto" ]]; then
  proto="$2"
  shift 2
fi
if [[ $# -lt 1 ]]; then
  sed -n '2,12p' "$0" >&2
  exit 1
fi

upload=""
if [[ "$1" == "--upload" ]]; then
  upload="$2"
  method="file.upload"
else
  method="$1"
fi

# 请求体经管道交给 curl，避免大文件 base64 超过单个命令行参数上限。
build_body() {
  if [[ "$method" == "tools/list" ]]; then
    jq -nc '{jsonrpc:"2.0", id:1, method:"tools/list", params:{}}'
    return
  fi
  if [[ -n "$upload" ]]; then
    base64 -w0 "$upload" | jq -Rsc --arg name "$(basename "$upload")" '{name:$name, content:.}'
  elif [[ $# -ge 2 && "$2" == @* ]]; then
    jq -c . "${2#@}"
  else
    jq -c . <<<"${2:-{\}}"
  fi | jq -c --arg method "$method" '{jsonrpc:"2.0", id:1, method:"tools/call", params:{name:$method, arguments:.}}'
}

headers=(-H "Content-Type: application/json")
if [[ -n "${BIOBOX_TOKEN:-}" ]]; then
  headers+=(-H "Authorization: Bearer ${BIOBOX_TOKEN}")
fi
host="${BIOBOX_HOST:-127.0.0.1}"
if [[ "$proto" == "mcp" ]]; then
  port="${BIOBOX_MCP_PORT:-17169}"
  rpc_method=tools/call
  [[ "$method" == "tools/list" ]] && rpc_method=tools/list
  headers+=(-H "Accept: application/json, text/event-stream" -H "Mcp-Protocol-Version: ${PROTOCOL_VERSION}" -H "Mcp-Method: ${rpc_method}")
  [[ "$method" != "tools/list" ]] && headers+=(-H "Mcp-Name: ${method}")
  meta=$(jq -nc --arg v "$PROTOCOL_VERSION" '{"io.modelcontextprotocol/protocolVersion":$v,
    "io.modelcontextprotocol/clientInfo":{name:"bioBox-example-test",version:"1.0.0"},
    "io.modelcontextprotocol/clientCapabilities":{extensions:{}}}')
  body() { build_body "$@" | jq -c --argjson meta "$meta" '.params._meta = $meta'; }
else
  port="${BIOBOX_JSONRPC_PORT:-17168}"
  body() { build_body "$@"; }
fi

if ! response=$(body "$@" | curl -sS --fail-with-body --max-time 120 "${headers[@]}" --data-binary @- "http://${host}:${port}/"); then
  echo "network error: ${response:-}" >&2
  exit 1
fi
# MCP 可能以 SSE 返回：取最后一条 data: 行。
if [[ "$response" == *"data: "* ]]; then
  response=$(grep '^data: ' <<<"$response" | tail -n1 | cut -c7-)
fi
if jq -e 'has("error")' >/dev/null <<<"$response"; then
  echo "protocol error: $(jq -c .error <<<"$response")" >&2
  exit 1
fi
if [[ "$method" == "tools/list" ]]; then
  jq -c .result <<<"$response"
  exit 0
fi
jq -r '.result.content[0].text' <<<"$response"
if [[ "$(jq -r '.result.isError' <<<"$response")" == "true" ]]; then
  exit 2
fi
