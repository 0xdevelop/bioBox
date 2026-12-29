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

## 从调用到验收

在服务所在主机的 Bash 中进入安装目录下的 `example_datas/`。默认路径如下。自定义安装前缀时替换第一行，源码调试时进入仓库的 `example_test/`。

```bash
cd "$HOME/.bioBox/example_datas"
./bbcall.sh --check
```

看到 `JSON-RPC test OK` 表示本机公开接口可用。自检固定请求 `127.0.0.1`，忽略代理、远端主机和凭证，只输出结论。普通调用使用 `BIOBOX_HOST`（默认 `127.0.0.1`）、`BIOBOX_JSONRPC_PORT`（默认 `17168`）和 `BIOBOX_MCP_PORT`（默认 `17169`）。在自己的电脑上运行时，回环地址指向自己的电脑。

### 先看原始响应和可用方法

只装了 curl 也能直接调用。JSON-RPC 统一向根路径 POST，按实例配置调整端口。

```bash
curl -q -sS --noproxy '*' http://127.0.0.1:17168/ \
  -H 'Content-Type: application/json' \
  --data-binary '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"test","arguments":{}}}'
```

预期 `result.isError` 为 `false`，`result.content[0].text` 为 `this is test method, request is success`。有 jq 时，随包脚本可以直接打印 text。查询完整目录使用 MCP 的 `tools/list`，可按方法名提取业务入参约束。

```bash
./bbcall.sh test '{}'
./bbcall.sh --proto mcp tools/list | jq -r '.tools[].name'
./bbcall.sh --proto mcp tools/list | jq '.tools[] | select(.name=="task.get") | .inputSchema'
```

调用其他方法时保持 `tools/call`，只替换 `params.name` 和 `params.arguments`。将参数对象直接传给 `bbcall.sh`，也可用 `@路径` 读文件或 `@-` 读标准输入。不要把整个 Schema 当作参数。省略参数时发送 `{}`。

目录列出服务注册的方法。能查到方法名仍需核对实现、权限和运行条件。例如，短信验证码方法已注册，当前版本暂不支持。

源码的 `bb_docs/api_methods.md` 由注册表生成，逐项列出默认准入、参数示例和约束。启用调试台时，可在 `http://127.0.0.1:17170/docs_api` 查阅。在调试台首页选择 JSON-RPC 或 MCP，填写参数后点击「复制调用命令」。复制前检查是否含敏感信息。release 默认关闭调试台，以上命令可独立使用。

### 用已有账号访问个人数据

以下示例适用于自签 JWT 模式。请使用本机服务或可信隧道，关闭 shell 跟踪。已有 JWT 或 API key 时，在当前终端隐藏输入。没有凭证时跳过这一步，直接用下一段登录。

```bash
read -rs -p 'JWT 或 API key: ' BIOBOX_TOKEN
printf '\n'
export BIOBOX_TOKEN
```

也可使用已有邮箱账号登录。密码经标准输入传递，登录成功只把访问令牌放入当前终端，不打印响应中的令牌。

```bash
unset BIOBOX_TOKEN
read -r -p '邮箱: ' bb_email
read -rs -p '密码: ' bb_password
printf '\n'
if BIOBOX_TOKEN=$(printf '%s\n' "$bb_email" "$bb_password" |
  jq -Rn '{login_method:"password",email:input,password:input}' |
  ./bbcall.sh auth.login.email @- |
  jq -er '.jwt_token // error(.error_msg // "登录失败")'); then
  export BIOBOX_TOKEN
else
  unset BIOBOX_TOKEN
fi
unset bb_email bb_password
```

原生 curl 把凭证放在请求头。下面只查询当前账号的任务。

```bash
printf 'Authorization: Bearer %s\n' "${BIOBOX_TOKEN:?请先设置 BIOBOX_TOKEN}" |
  curl -q -sS --noproxy '*' http://127.0.0.1:17168/ \
    -H @- -H 'Content-Type: application/json' \
    --data-binary '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"task.list","arguments":{}}}'
```

### 核对只读结果

下列命令只打印核验所需的字段。无需上传文件、提交任务或准备资源。

```bash
./bbcall.sh auth.jwt_token.check '{}' | jq -e '.auth_source // error(.error_msg)'
./bbcall.sh task.list '{}' | jq -e '(.tasks // error(.error_msg)) | length'
./bbcall.sh --proto mcp file.list '{}' | jq -e '(.files // error(.error_msg)) | length'
./bbcall.sh resource.availability '{}' | jq -e '(.sets // error(.error_msg)) | map({set,available,runtime_state,resource_state})'
```

| 核验项 | 预期与判断 |
|---|---|
| 当前身份 | 登录令牌返回 `session`，API key 返回 `api_key`。两者均可查看本人的密钥记录，签发、吊销和删除需要登录会话。 |
| 我的任务、我的文件 | 数字是本次返回的记录数。空数组显示 `0`，新账号无需造数据。 |
| 功能可用性 | 每项单独判断 `available`。`false` 表示该项暂不可用，查询本身可以成功。无需调用管理员操作来完成本节检查。 |

记录验收时写明版本、协议、方法、预期和实际结果。只记录必要的计数、状态或错误码，不分享账号、凭证或原始响应。结束后执行 `unset BIOBOX_TOKEN` 清除本终端的凭证变量。

### 调用失败时

- curl 连接失败时，核对调用所在主机、监听地址和协议端口。顶层 `error` 表示协议请求失败。
- 有 `result` 时检查 `result.isError`。即使 HTTP 为 200，`true` 也表示业务失败，`content[0].text` 中有 `error_code` 和 `error_msg`。业务 JSON 需再解析一次，`test` 返回纯文本。
- `10001` 先比对运行实例的方法目录，`10002` 查看当前实现或运行条件是否支持，`10003` 核对必填字段和类型，`10004` 核对凭证有效期、凭证种类、权限与数据归属。一次只传一种凭证。
- 普通 `bbcall.sh` 调用成功返回 0，业务失败返回 2，本地参数或传输、协议错误返回 1。脚本接管道时，用 Bash 的 `set -o pipefail` 防止后续命令掩盖失败。单独运行脚本后可立即用 `echo "$?"` 查看它的退出码。

## 可选示例

以下示例涉及个人文件或任务，按需要逐项执行。仅核验服务和个人查询时，到上一节即可结束。

### 流程 1：行业文件上传（file.*）

用当前普通账号上传文件，保存返回的编号，再用同一凭证查询。可将 `sample` 换成自己的文件路径。

```bash
set -o pipefail
sample=files/5o45.cif
file_args=$(./bbcall.sh --upload "$sample" | jq -ce 'select(.file_id) | {file_id}') &&
  ./bbcall.sh file.get "$file_args" &&
  ./bbcall.sh --proto mcp file.list |
    jq -e --argjson saved "$file_args" '.files[] | select(.file_id == $saved.file_id)'
```

`file.get` 返回文件名、字节数和 `sha256` 等元数据，可与本地原文件核对。清理本次上传时，用同一账号单独执行 `./bbcall.sh file.delete "$file_args"`。成功后返回 `deleted: true`，再次查询该编号返回 `10003 file not found`。

- 上传返回 `file_id` 与 `ref`（`bbfile:<file_id>`），业务参数用 `ref` 引用。
- 只收 pdb/cif/sdf/mol/mol2/a3m；扩展名与内容不符、base64 损坏、原文超过 3141632 字节（3 MiB − 4 KiB）均返回 `error_code 10003`。
- 另一个普通账号的列表只包含自己的文件。用该账号查询或删除上一步的编号，均返回 `10003 file not found`，脚本退出码为 2。
- 文件落在二进制所在目录 `data/files/<user_id>/<file_id>/`。

### 流程 2：输入校验（*.input.validate）

```
./bbcall.sh protenix.input.validate @params/protenix_deca_ala.json
sed "s/<file_id>/$FILE_ID/" params/pxdesign_pdl1.json > ../tmp/pxdesign_pdl1.json
./bbcall.sh --proto mcp pxdesign.input.validate @../tmp/pxdesign_pdl1.json
```

预期：
- 通过返回 `{"valid": true, "normalized": …, "summary": …}`，无副作用。
- 失败返回 `10003`，`error_msg` 以字段路径开头，如 `input_data[0].sequences[0].proteinChain.sequence: invalid residue 'B' at 7`、`input_data.target.file: bbfile:<id>: file not found`。

### 流程 3：组合接口提交与取结果（flow.*）

```
./bbcall.sh flow.protenix.predict @params/protenix_deca_ala.json        # 返回 task_id
./bbcall.sh --proto mcp flow.pxdesign.design @../tmp/pxdesign_pdl1.json
./bbcall.sh flow.task.result '{"task_id":"<task_id>"}'                  # 轮询直到 task.run_status=done
```

预期：
- 提交即返回 `task_id`（`run_status: queued`）与 `steps`；任务 `method` 记基础方法名（`protenix` / `pxdesign`）。
- 校验失败不入队，`error_msg` 以出错的基础方法名开头，如 `protenix.input.validate: …`、`file.get: file not found`、`pxdesign.input.validate: …`。
- 任务 `done/success` 后 `flow.task.result` 返回 `artifacts` 与 `top_structure`（base64 CIF）。十丙氨酸约 1 分钟，PD-L1 preview 约 3 分钟（GB10）。
