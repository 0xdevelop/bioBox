#!/usr/bin/env python3
"""bioBox 统一调用客户端（仅标准库）。

用法:
  bbcall.py [--proto jsonrpc|mcp] <method> [arguments-json | @file.json]
  bbcall.py [--proto mcp] tools/list
环境变量:
  BIOBOX_HOST (缺省 127.0.0.1)  BIOBOX_JSONRPC_PORT (17168)  BIOBOX_MCP_PORT (17169)
  BIOBOX_TOKEN  Bearer 凭证（JWT 或 ptxk_ API key），Public 方法可不带
输出: content[0].text 的 JSON（原样）。退出码: 0 成功, 2 业务错误(isError=true), 1 协议/网络错误。
"""
import json
import os
import sys
import urllib.request

PROTOCOL_VERSION = "2026-07-28"


def call(method, arguments=None, proto="jsonrpc", token=None):
    host = os.environ.get("BIOBOX_HOST", "127.0.0.1")
    token = token if token is not None else os.environ.get("BIOBOX_TOKEN", "")
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    if method == "tools/list":
        body = {"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {}}
    else:
        body = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": {"name": method, "arguments": arguments or {}}}
    if proto == "mcp":
        port = os.environ.get("BIOBOX_MCP_PORT", "17169")
        headers.update({"Accept": "application/json, text/event-stream",
                        "Mcp-Protocol-Version": PROTOCOL_VERSION,
                        "Mcp-Method": body["method"]})
        if method != "tools/list":
            headers["Mcp-Name"] = method
        body["params"]["_meta"] = {
            "io.modelcontextprotocol/protocolVersion": PROTOCOL_VERSION,
            "io.modelcontextprotocol/clientInfo": {"name": "bioBox-example-test", "version": "1.0.0"},
            "io.modelcontextprotocol/clientCapabilities": {"extensions": {}},
        }
    else:
        port = os.environ.get("BIOBOX_JSONRPC_PORT", "17168")
    request = urllib.request.Request("http://%s:%s/" % (host, port), data=json.dumps(body).encode(),
                                     headers=headers, method="POST")
    with urllib.request.urlopen(request, timeout=120) as response:
        envelope = json.loads(response.read().decode())
    if "error" in envelope:
        raise RuntimeError("protocol error: %s" % json.dumps(envelope["error"], ensure_ascii=False))
    result = envelope.get("result", envelope)
    if method == "tools/list":
        return False, result
    text = (result.get("content") or [{}])[0].get("text", "")
    try:
        value = json.loads(text)
    except ValueError:
        value = text
    return result.get("isError") is True, value


def main(argv):
    proto = "jsonrpc"
    if len(argv) >= 2 and argv[0] == "--proto":
        proto, argv = argv[1], argv[2:]
    if not argv:
        print(__doc__, file=sys.stderr)
        return 1
    arguments = {}
    if len(argv) > 1:
        raw = argv[1]
        if raw.startswith("@"):
            with open(raw[1:], encoding="utf-8") as handle:
                raw = handle.read()
        arguments = json.loads(raw)
    try:
        is_error, value = call(argv[0], arguments, proto)
    except Exception as error:  # noqa: BLE001 - CLI boundary
        print(str(error), file=sys.stderr)
        return 1
    print(json.dumps(value, ensure_ascii=False))
    return 2 if is_error else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
