#!/usr/bin/env bash

set -euo pipefail

project_path=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "${project_path}"

MODULE="github.com/0xdevelop/bioBox"

# ─── 工具链同步：从本仓 go.mod 锁定版本装到 $GOBIN ────────────────────────
echo ">>> 同步工具链版本 (从 go.mod)"
go install google.golang.org/protobuf/cmd/protoc-gen-go
go install google.golang.org/grpc/cmd/protoc-gen-go-grpc

# gen_domain 跑 protoc 为一个 domain 内的所有 .proto 生成 go + grpc 代码。
# 每个 domain 使用独立 -I，内部 .proto 使用扁平 import "xxx.proto"。
#   $1  label
#   $2  domain proto dir
#   $3+ proto 文件名
gen_domain() {
  local label="$1"
  local proto_dir="$2"
  shift 2
  local proto_files=("$@")

  if [ ${#proto_files[@]} -eq 0 ]; then
    echo "!! [${label}] gen_domain 需要至少 1 个 .proto 文件名"
    exit 1
  fi

  local proto_paths=()
  for p in "${proto_files[@]}"; do
    if [ ! -f "${proto_dir}/${p}" ]; then
      echo "!! [${label}] proto 源不存在: ${proto_dir}/${p}"
      exit 1
    fi
    proto_paths+=("${proto_dir}/${p}")
  done

  echo ">>> 生成 ${label} (${#proto_files[@]} files)"
  protoc \
    --go_out=. --go_opt=module="${MODULE}" \
    --go-grpc_out=. --go-grpc_opt=module="${MODULE}" \
    -I "${proto_dir}" \
    "${proto_paths[@]}"
  echo ">>> ${label} 完成"
}

# sync_external_proto 从邻接仓复制 .proto 到本仓并重写 go_package。
#   $1  external src
#   $2  local dst
#   $3  go_package
sync_external_proto() {
  local src="$1"
  local dst="$2"
  local pkg="$3"

  if [ ! -f "$src" ]; then
    return 1
  fi

  mkdir -p "$(dirname "$dst")"
  cp "$src" "$dst"
  awk -v pkg="$pkg" '/^option go_package/ {
    print "option go_package = \"" pkg "\";"
    next
  } { print }' "$dst" > "${dst}.tmp" && mv "${dst}.tmp" "$dst"
}

# ─── 显式注册本仓 gRPC 契约 ────────────────────────────────────────────────

gen_domain api_grpc \
  "bb_api/bb_api_grpc/proto" \
  api.proto

echo ">>> 全部完成。当前输出："
find bb_api/bb_api_grpc/bb_protobuf -name "*.pb.go" -type f | sort
