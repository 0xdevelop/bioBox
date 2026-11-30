# file.* 行业文件基础接口

除 PDB/CIF 等行业文件外，业务输入一律走参数。行业文件先上传，业务参数里用 `bbfile:<file_id>` 引用。

| 方法 | 入参 | 出参 |
|---|---|---|
| `file.upload` | `name`（扩展名决定格式）、`content`（标准 base64） | `file_id` `ref` `name` `format` `size` `sha256` `created_at` |
| `file.get` | `file_id` | 同上（不含内容） |
| `file.list` | 无 | `files`（新→旧，最多 100 条） |
| `file.delete` | `file_id` | `{file_id, deleted:true}`；被未完成任务引用时拒绝 |

规则：
- 格式：`pdb` `cif`（`.mmcif` 记为 cif）`sdf` `mol` `mol2` `a3m`。扩展名与内容双重校验，文本中含 NUL 拒绝。
- 大小：解码后 ≤ 3141632 字节（3 MiB − 4 KiB）。余量保证 base64 后在 JSON-RPC/MCP/WS/gRPC 共同的 4 MiB 单帧内。
- 归属：只能看、删、引用自己的文件。他人的与不存在的一样返回 `10003 file not found`。
- 存放：二进制所在目录 `data/files/<user_id>/<file_id>/<file_id>.<format>`，写入先落 `tmp/uploads` 再原子改名。不依赖 CWD，整包目录可整体打包迁移。
- 错误码：参数、格式、大小、归属问题 `10003`；未登录 `10004`。
