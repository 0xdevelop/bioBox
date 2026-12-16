# bioBox 业务挂载说明

这是承载关系说明，不是业务前端。
程序级 runtime 承载下面挂上去的计算。
业务前端是 `bb_frontend` 里手写的页面，
和这份说明不是同一个东西。

与 [bioBox 业务挂载说明](biobox_runtime.html) 是同一张可点击的图。
点节点看详情。
存储不单列成步骤，API 执行器不指向存储。
测试台可选多种协议。业务 Web 通过 MCP 调用已注册方法。
前置检查通过才调用 Protenix（v1 / v2）或 pxdesign（现阶段一种）。

## 程序级 runtime

四面同时属于 main。
它们承载 Protenix 和 pxdesign，
不排成这两条计算前面的步骤。

### 选配置

debug 用 `./example_files/config_local.yaml`。
test 与 release 用 `./conf/config.yaml`。
读失败或解析失败时进程退出，不继续听协议。
文件不存在时写出缺省再加载。
生成的缺省只监听 `127.0.0.1`。
对外部署改配置里的地址。

### 监听

`ApiConfig.Validate` 拒绝空地址和非法端口，
代码不补本机地址。
通过后 `StartAPIServices` 按 `Enabled` 启动
JSON-RPC、MCP、WebSocket、gRPC。
每种自己的绑定地址。
业务入口都是 `tools/call`。

`APIExecuter` 只收这一次 `tools/call`，
取出 name 和 arguments，
门禁通过后调用已注册的 Execute。
它不指向存储。
存储属于 runtime 已经打开的数据面。
Execute 要用库就用那一面。

生成缺省从 17168 起，只绑 `127.0.0.1`。
示例文件里 JSON-RPC 是 `0.0.0.0:13001`，
MCP 13002，WebSocket 13004，gRPC 13005。
实际听哪一个，以被选中的那份配置为准。

### 调度

监听启动之后，main 调用 `PolicyServicesStart`。
循环按空闲名额派发单次 Worker。
Worker 调用 `ExecuteNextQueuedTask`，
认领后把受理时的 arguments 交回同一个 Execute。
Worker 不常驻。

生成缺省里 `max_workers` 为 1，
`workers_scaller` 为 1。
名额是 CPU 数乘倍率，再受 `max_workers` 封顶。
长任务占着原名额，直到这次结束。

### 容错

重启留下的 `running`、
且不在本进程执行集合里的任务，
由 `RequeueOrphanedTasks` 捞回，
再进入同一个 Execute。
`execute_timeout_enabled` 为 true 时，
从这次开始执行起算超时，
到期取消进程组，任务记 `system_error`。

`task.cancel` 先写下取消，
再取消 Execute 的 context。
进程组退出后才落 done/cancelled。
停机取消在途 Execute。
一条计算失败不把另一条或整个服务记成失败。

## 业务挂载

两条挂在上面这层 runtime 上。
先挂上，再按各自阈值做同一套前置检查，符合才调用。

### 挂到已有 runtime 上

`bb_ability/ability.go` 的 `LoadAbilityAPIMethods`
显式调用两个适配包的 `Load`，
再加载 `protenix` 与 `pxdesign`。
没有 init 自注册。
适配包只提供这一次检查用的阈值，不另注册 API。

两个方法注册时 `Async` 为 true，受保护。
四个协议都把 `tools/call` 交给 `APIExecuter`。
门禁通过后 `AcceptAsyncTask` 写入 queued 任务并返回 `task_id`。
这一步不启动包装命令。
调度认领后才调用同一个 Execute。

### Protenix

方法名 `protenix`。
必填 `input_data`（官方输入 JSON，见 `docs/bb_service/ability_protenix.md`）；`out_dir` 可选。
`version` 只允许 v1 或 v2，缺省 v1，不进入 CLI 参数。
`dtype` 只允许 bf16 或 fp32。
参数不对记 `preparation_failed`，不组命令。

`version_runtimes.v1.binary` 非空时，
v1 或缺省用它，否则回退 `cli_cfg.protenix.binary`。
v2 必须有 `version_runtimes.v2.binary`。
为空就返回 `protenix v2 CLI binary is not configured`，
不用 v1 的路径。
集合名是 `protenix.v1` 或 `protenix.v2`。
v2 自己写了 resources 就用那一组，没写则沿用上级 resources。

选中的命令文件名仍是 `protenix-run`
且 version 不是 v1 时，
返回 `runtime resource branch unsupported`，
不暂存输入、不启动进程。

### pxdesign

方法名 `pxdesign`。
必填 `input_data`（上游面向用户的 YAML 字段，见 `docs/bb_service/ability_pxdesign.md`）；`dump_dir` 可选。
preset 只允许 preview、extended、custom。
dtype 只允许 fp32、bf16。
没有 `version_runtimes`。

`bb_ability_adapter_pxdesign.Resolve` 只取 `cli_cfg.pxdesign`。
binary 为空返回 `pxdesign CLI binary is not configured`，
不猜路径，也不借用 Protenix。
集合名 `pxdesign.preview`。
官方文件名是 `pxdesign-run` 时，
清单必须盖住 runtime conf 里算出的那一组文件。

### 同一套前置检查

两条都调用 `bb_cli_proc.ConfirmCommandReady`。
官方包装再核清单、参数和已安装运行环境。
权重按已配置 sha256 与大小核对，不在这次调用里下载。
差异只是这一条已经 Resolve 出来的 binary、参数和阈值。

符合才继续。
不符合就写明先走 `resource.prepare`，
不暂存输入、不启动这一条，
也不拖垮另一条或服务。
`resource.status` 只查询。
`main` 不接受 `resource` 参数，包装不再调用它。

### 符合才调用

检查通过后才暂存输入：
`input_data` 写到 `work_root/<task_id>/input/`，
`bbfile:` 引用的已上传文件拷到 `input/files/`。
不接受服务器路径。
真实输出目录是作业目录下的 `output/`。
Protenix 的 `out_dir`、pxdesign 的 `dump_dir`
只做必填校验，不拿去当 CLI 的输出路径。
pxdesign 再按正文里的相对路径拷伴随文件。

当前 CLI 只在 bioBox 所在机器执行。`cli_cfg.protenix.host` 和 `cli_cfg.pxdesign.host` 均留空。
bioBox 在本机检查运行环境和资源，并在 `work_root` 暂存输入、读取产物。
`Spec.Host` 去掉首尾空白后仍非空时，`bb_cli_proc.Run` 拒绝启动对应命令，不会调用 SSH。
即使两端共享相同路径，当前也不支持分机执行。

用 Mac 上的 GoLand 远程调试运行在 Spark 上的 bioBox 时，“本机”指 Spark。
IDE 的远程调试不改变任务执行位置。上述检查、文件读写和 CLI 执行都在 Spark 完成，两项 `host` 仍留空。

Protenix 包装加载 `conf/protenix.env` 和 venv 后执行 Python，
子命令只接受 `pred`。`--use_msa` 必须是 false。
pxdesign 包装加载 `conf/pxdesign.env`，
子命令只接受 `pipeline`，preset 必须是 preview。

`Run` 用新进程组。
标准输出和错误写进作业目录的 `run.log`。
Start 失败记 launch_failed，非 0 退出记 process_failed。
取消时先向整个进程组发 SIGTERM，
等待 `cancel_grace_seconds`，再 SIGKILL。
Python 返回 0 但 `output/ERR/` 非空时包装退出 3。
这些状态写在任务上。

## 调用方

调用方在挂载外面。
它们调用已经挂上的 API。
`enabled` 只决定是否把这个面提供出来。

### test_ui

test_ui 是多协议 API 调试台。

`test_ui_cfg.enabled` 缺席时，非 release 开、release 关。
显式 true 或 false 覆盖这个缺省。
main 只在 `TestUIEnabled` 为真时调用 `LoadTestWeb`。
显式 false 不监听。embed 仍在二进制里。

页面里可以选 JSON-RPC、MCP、WebSocket、gRPC，也可以选 REST。
选中的协议经调试台代理转到对应入口，
调的是同一批已注册方法，
包括 `protenix`、`pxdesign` 和 `task.get`。
调试台自己不跑这两条计算。

地址不合法只记错误，不因此停掉已经启动的 API。
示例文件是 `127.0.0.1:13003`。
生成缺省是 `127.0.0.1:17170`。

### bb_frontend

手写页面在 `bb_frontend`。
show_yeah 不是这个 frontend。

`FrontendServicesStart` 按 `frontend_cfg.enabled` 提供这个页面。
缺省开。显式 false 不监听，embed 仍在二进制里。
内嵌页面按当前页面主机名和实例配置的 MCP 端口发送 `tools/call`。在页面登录后，后续调用通过 Bearer 携带会话凭证。

两个表单只提交参数（`input_data`），结构文件经 `file.upload` 上传后以 `bbfile:<file_id>` 引用。每个表单都有自己的任务状态和输出区。登录后业务页为 `/` 或 `/business`（含本账号任务列表、取消与产物），管理页为 `/manage`（仅 admin 可见入口，可管理用户、全站任务、会话和资源准备）。`resource.status` / `resource.prepare` 仅 admin 可调用。

受理返回 `task_id` 之后，
该条每 2 秒调用 `task.get`，
直到 `run_status` 为 done 或调用出错。
转盘画布只读这两条当前的状态文本，
按 PROTENIX、PXDESIGN 两条车道显示。
转盘不发起 `tools/call`。

示例文件前端地址是 `127.0.0.1:13006`。
生成缺省是 `127.0.0.1:17173`。
端口被占用时 main 返回。
