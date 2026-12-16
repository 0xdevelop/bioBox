# bioBox 示例与检查工具

源码中的 `example_test/` 保存 bioBox 自有材料。新构建的主程序包把它们和选定的第三方示例放在 `example_datas/`。请在交付目录内使用下面的相对路径。升级会保留老版本安装时留下的 `example_test/`。

想先确认服务是否响应，可在服务启动后运行 `./bbcall.sh --check`。无需登录，不上传文件，也不会提交计算任务。

## 目录

| 路径 | 内容 |
|---|---|
| `bbcall.sh` | 统一调用客户端（curl + jq），JSON-RPC 或 MCP 调任意注册方法 |
| `params/` | 正式参数：`protenix_deca_ala.json`（十丙氨酸）、`pxdesign_pdl1.json`（5o45 PD-L1，需替换 `<file_id>`） |
| `INDEX.md` | 构建时生成。逐项列出原始仓库、提交、文件路径及大小。本机包缺少子模块时，索引会标出未收录的文件。 |
| `files/` | 从锁定提交取得的原始示例。文件来源以本包索引为准，第三方输入格式与 bioBox 的 `params/` 不同。 |

## 本机匿名检查

服务已启动时运行 `./bbcall.sh --check`。它只向 127.0.0.1 的 JSON-RPC 端口调用公开的 `test`，默认端口为 17168，可用 `BIOBOX_JSONRPC_PORT` 指定。该检查忽略远端地址和认证凭证，不上传文件，只报告成功或失败。检查成功表示 API 调用链可用。下列普通业务调用会使用配置的主机和凭证并输出业务响应，请勿将响应作为匿名检查报告分享。

## 环境

```
export BIOBOX_HOST=127.0.0.1 BIOBOX_JSONRPC_PORT=17168 BIOBOX_MCP_PORT=17169
export BIOBOX_TOKEN=<JWT 或 ptxk_ API key>   # 用完 unset，不写入文件
```

## 流程 1：行业文件上传（file.*）

```
./bbcall.sh --upload files/5o45.cif
./bbcall.sh --proto mcp file.list
./bbcall.sh file.get '{"file_id":"<file_id>"}'
./bbcall.sh file.delete '{"file_id":"<file_id>"}'
```

预期：
- 上传返回 `file_id` 与 `ref`（`bbfile:<file_id>`），业务参数用 `ref` 引用。
- 只收 pdb/cif/sdf/mol/mol2/a3m；扩展名与内容不符、base64 损坏、原文超过 3141632 字节（3 MiB − 4 KiB）均返回 `error_code 10003`。
- 他人的 `file_id` 与不存在的一样返回 `10003 file not found`。
- 文件落在二进制所在目录 `data/files/<user_id>/<file_id>/`。

## 流程 2：输入校验（*.input.validate）

```
./bbcall.sh protenix.input.validate @params/protenix_deca_ala.json
sed "s/<file_id>/$FILE_ID/" params/pxdesign_pdl1.json > ../tmp/pxdesign_pdl1.json
./bbcall.sh --proto mcp pxdesign.input.validate @../tmp/pxdesign_pdl1.json
```

预期：
- 通过返回 `{"valid": true, "normalized": …, "summary": …}`，无副作用。
- 失败返回 `10003`，`error_msg` 以字段路径开头，如 `input_data[0].sequences[0].proteinChain.sequence: invalid residue 'B' at 7`、`input_data.target.file: bbfile:<id>: file not found`。

## 流程 3：组合接口提交与取结果（flow.*）

```
./bbcall.sh flow.protenix.predict @params/protenix_deca_ala.json        # 返回 task_id
./bbcall.sh --proto mcp flow.pxdesign.design @../tmp/pxdesign_pdl1.json
./bbcall.sh flow.task.result '{"task_id":"<task_id>"}'                  # 轮询直到 task.run_status=done
```

预期：
- 提交即返回 `task_id`（`run_status: queued`）与 `steps`；任务 `method` 记基础方法名（`protenix` / `pxdesign`）。
- 校验失败不入队，`error_msg` 以出错的基础方法名开头，如 `protenix.input.validate: …`、`file.get: file not found`、`pxdesign.input.validate: …`。
- 任务 `done/success` 后 `flow.task.result` 返回 `artifacts` 与 `top_structure`（base64 CIF）。十丙氨酸约 1 分钟，PD-L1 preview 约 3 分钟（GB10）。
