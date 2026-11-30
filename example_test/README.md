# example_test

正式测试资产：预置流程、调用客户端、正式参数、业务必需的上传样例。临时测试产物不放这里（放仓库 `./tmp`）。

## 目录

| 路径 | 内容 |
|---|---|
| `bbcall.py` | 统一调用客户端（仅标准库），JSON-RPC 或 MCP 调任意注册方法 |
| `files/5o45.cif` | PD-L1 靶标结构（上游 PXDesign `examples/5o45.cif`，498156 字节），PXDesign 设计用 |

## 环境

```
export BIOBOX_HOST=127.0.0.1 BIOBOX_JSONRPC_PORT=17168 BIOBOX_MCP_PORT=17169
export BIOBOX_TOKEN=<JWT 或 ptxk_ API key>   # 用完 unset，不写入文件
```

## 流程 1：行业文件上传（file.*）

```
python3 bbcall.py file.upload "{\"name\":\"5o45.cif\",\"content\":\"$(base64 -w0 files/5o45.cif)\"}"
python3 bbcall.py --proto mcp file.list
python3 bbcall.py file.get '{"file_id":"<file_id>"}'
python3 bbcall.py file.delete '{"file_id":"<file_id>"}'
```

预期：
- 上传返回 `file_id` 与 `ref`（`bbfile:<file_id>`），业务参数用 `ref` 引用。
- 只收 pdb/cif/sdf/mol/mol2/a3m；扩展名与内容不符、base64 损坏、原文超过 3141632 字节（3 MiB − 4 KiB）均返回 `error_code 10003`。
- 他人的 `file_id` 与不存在的一样返回 `10003 file not found`。
- 文件落在二进制所在目录 `data/files/<user_id>/<file_id>/`。
