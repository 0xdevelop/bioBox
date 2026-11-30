# flow.* 组合接口

组合接口把几个基础方法按固定顺序串起来，对外是一次调用。注册表 `SupportedMethod.Composite` 按序列出内部步骤，注册时写进方法描述开头（`【组合接口】内部步骤：a → b`），`api_methods.md` 与 MCP 工具描述都能看到。

| 方法 | 内部步骤 | 出参 |
|---|---|---|
| `flow.protenix.predict` | `protenix.input.validate` → `protenix` | `task_id` `run_status` `summary` `steps` |
| `flow.pxdesign.design` | `file.get` → `pxdesign.input.validate` → `pxdesign` | `task_id` `run_status` `target` `summary` `steps` |
| `flow.task.result` | `task.get` → `task.artifacts` → `task.artifact` | `task` `artifacts?` `top_structure?` `steps` |

规则：
- 每一步直接调用该基础方法注册的同一个 Go 函数。手动按顺序调基础方法，得到的任务 `method` 与 `input_payload` 与组合完全一致。
- 提交类组合入参与对应基础方法相同（同一 schema）。先同步跑与基础方法相同的校验，通过后调用与 `APIExecuter` 相同的 `AcceptAsyncTask` 入队，任务记基础方法名，入队即返回 `task_id`。推理只在 Worker 里跑，组合不等待。
- 失败：`isError=true`，`error_code` 是出错步骤的原错误码，`error_msg` 以该步方法名开头，例如 `protenix.input.validate: input_data[0].sequences[0].proteinChain.sequence: invalid residue 'B' at 7`、`file.get: file not found`。校验失败不入队。
- `flow.pxdesign.design` 的 `file.get` 入参取自 `input_data.target.file` 的 `bbfile:<file_id>`。
- `flow.task.result` 只读：任务未到 `done/success` 时只返回 `task`，不算错误。完成后列产物，并读取首选结构（PXDesign 取 `passing-*/rank_1.cif`，其次 `orig_designed/rank_1.cif`；Protenix 取 `*_sample_0.cif`；否则第一个 CIF），base64 放在 `top_structure.content`。
- 不提供通用 batch，也不提供“提交并等待”。
