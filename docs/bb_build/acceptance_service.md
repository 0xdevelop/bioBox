# Spark 现有实例的远程接口核验（2026-12-29）

Spark 上的用户级 `bioBox.service` 正在运行，程序为 Linux ARM64 的 `v0.0.24` Test 构建（`75d0e0808c`）。同一进程监听 `127.0.0.1:17168` 至 `17173`。Mac 通过 SSH 转发访问原进程，使用工作树的 `example_test/bbcall.sh` 核验。

| 场景 | 实测结果 |
| --- | --- |
| 公开调用 | JSON-RPC `test` 成功，MCP `tools/list` 返回 45 项，其中包含 `file.*`、`task.*` 和 `flow.task.result`。 |
| 匿名准入 | `file.upload`、`file.list`、`task.list`、`task.get`、`task.cancel`、`flow.task.result` 在两种协议下均返回 `10004`，客户端退出码均为 2。 |
| 登录后的验收边界 | 运行中进程使用的 SQLite 用户数为 0，`auth_cfg.admin_users` 为空。当前登记首个账号会取得管理员角色。首任管理员归属待确定，普通账号上传、任务取消和结果读取仍待实机验收。 |

# 随包文件调用验收（2026-12-29）

基于 `main` 的 `53433c0` 和本次 `bbcall.sh` 上传修复，在 macOS ARM64 构建 release 模式服务，使用回环端口和隔离 SQLite。从 `bb_source_stage_examples` 生成的 `example_datas/` 调用。两名测试用户均经注册和登录，并以 `auth.jwt_token.check` 确认角色为 `user`。

| 场景 | 实测结果 |
| --- | --- |
| Mac 和 GNU 编码器 | 原脚本在 Mac 读取文件时退出 1。修复后分别用系统 `base64`、GNU coreutils 9.13 通过 JSON-RPC 和 MCP 上传。样本含 CRLF，文件名含前导 `-`、空格和中文。4 次上传均保留文件名，返回的大小和 SHA-256 与原件一致，落盘内容逐字节一致。 |
| 两个账号的可见性 | 两个账号各自先上传一个文件，再通过两种协议查询。各自的非空列表中只出现自己的文件。本人可查到元数据，对方查询和删除同一个编号均返回 `10003 file not found`，脚本退出 2。 |
| 跨协议删除 | 用另一种协议删除本人刚上传的文件，得到 `deleted: true`。两种协议再次查询均返回 `10003`，列表恢复为空，落盘文件也已移除。 |
| 大小与失败路径 | 两种协议均接收 3,141,632 字节，多 1 字节返回 `10003`。省略路径、文件不存在、传入目录、文件不可读四种情况均在调用 curl 前退出 1。扩展名与内容不符时，服务拒绝，脚本退出 2。 |

从交付目录原样执行[随包文件示例](../../example_test/README.md#流程-1行业文件上传file)和单独的清理命令也已通过。示例文件为 498,156 字节，查询结果和列表中的摘要均与原文件一致。Spark 现场仍待复验。

# curl 调用与默认准入核验（2026-12-28）

基于 `v0.0.24`（`75d0e08`）和本次示例、生成器改动，在 macOS ARM64 上分别构建 test、release 模式的本机服务。每次使用独立临时目录、默认 SQLite 和临时账号，邮件发送关闭。沿用 `bb_source_stage_examples` 交付 [随包示例](../../example_test/README.md#从调用到验收)，从生成的 `example_datas/` 执行。以下结果限于本机接口层。

| 检查 | 预期与实测结果 |
| --- | --- |
| [生成文档](../../bb_docs/api_methods.md)与实例 | 再次执行 `./gen_api_docs.sh` 内容不变。MCP `tools/list` 返回 45 项。按协议排除门禁字段 `jwt_token` 后，方法名和业务输入 Schema 逐项一致。 |
| 已发布脚本 | 从 `v0.0.24` 标签取出原版 `bbcall.sh`，显式传 `{}`，复测匿名调用、方法目录、邮箱登录、个人查询和退出登录，均通过。 |
| 调试台与正式模式 | test 模式浏览器打开 `/docs_api`，显示两段 curl 和 45 项默认准入。release 模式未监听调试台端口，原生 curl 和脚本仍能调用。 |
| 匿名与登录 | 两份文档中的 curl 命令原样执行通过。匿名 `test` 返回成功文本，普通账号用邮箱登录后，`task.list` 返回空数组。 |
| 普通账号 | JSON-RPC 和 MCP 均可查询本人的任务和文件。新账号两项计数均为 0。`resource.availability` 返回逐项状态，管理员方法 `resource.sets` 拒绝普通账号并返回 `10004`。 |
| 凭证边界 | 普通账号的 API key 可读取本人密钥记录，不能签发、吊销或删除密钥。登录会话吊销该 key 后，使用该 key 查询被拒。退出登录后，原会话同样被拒。 |
| 失败判断 | 未注册方法、暂不支持的短信验证码校验、缺少任务编号、无效凭证依次返回 `10001`、`10002`、`10003`、`10004`，脚本退出码为 2。传入多个 JSON 对象或选错目录协议时脚本退出码为 1。 |

目录核对覆盖全部注册项。实际调用限于上述场景，未在 Spark 上复测本次改动，未执行计算任务、资源准备或正式部署。下方保留历史记录，现行安装约定见[安装手册](../dev/install.md)。

# 历史安装记录（2026-11-17 Asia/Shanghai UTC+8）

- 正式安装只走发布包里的 `install_protenix_service.sh`（root，`APP_DIR=/protenix_service`，单元在 `/etc/systemd/system`，`User=root`，`WantedBy=multi-user.target`，保留 `KillMode=control-group`）。Protenix / PXDesign 运行时装在 `/protenix_service/runtime/{protenix,pxdesign}`，与服务同一个 zip、同一个 install 流程；`conf/config.yaml` 的 `cli_cfg` 指向 `/protenix_service/runtime/<app>/bin/<app>-run`。
- 独立模式保留：单产品包 `protenix_*.zip` / `pxdesign_*.zip` 的 `install_<app>.sh` 仍默认装到 `~/.local/share/<app>`、可用 `<APP>_PREFIX` 覆盖；只有整合包由 `install_protenix_service.sh` 显式传入 `<APP>_PREFIX=/protenix_service/runtime/<app>`，两种模式互不干扰。
- 本轮只改仓库，没有在本机安装：未写 `/protenix_service`、`/etc`，未启动或启用任何 systemd 单元，未用 sudo。install 脚本只在 `tmp/` 下的 bwrap 假根（`/protenix_service`、`/etc/systemd/system` 绑定到临时目录，systemctl 为记录桩，运行时 GPU/pip 安装步骤为桩）里验证，验完已删除。

# 超时改为显式 enabled 开关；常驻部署已撤除（2026-11-17 Asia/Shanghai UTC+8）

- 按 project_template_go `8c0c5e1` 移植：新增 `policy_cfg.task_lifecycle_timeout_enabled` 与 `cli_cfg.execute_timeout_enabled`，均为 bool、默认 `false`，示例配置写成显式 `false`。`false` 时忽略对应 seconds；`true` 时 seconds 必须为正整数（秒），`0` 或负数在配置加载时报错，不再用 `0` 暗示关闭或无限。整体超时从 `created_at` 起算，单次 Execute 超时从本次开始执行起算。当前行为不变（两项都是 `false`）。
- 本机 `example_files/config_local.yaml` 未改（sha256 仍为 `684b906075c72cd76806cafd645bb7da9c6ac6b235550b5e77eaf15f0e31bf6c`），它不含这些字段，按缺省 `false` 正常加载。
- 下节的用户级常驻部署未经用户同意，已撤除：`protenix_service.service` 已 `disable --now`，单元文件已删除并 `daemon-reload`，`/home/<user>/.local/share/protenix_service` 已删除，`18001–18006` 不再监听。后续如需临时调试服务，二进制与配置放在本仓库顶层（gitignore 覆盖），用完即停并删除。

# 已撤销的临时调试记录：用户级常驻部署（2026-11-16 21:15–21:17 Asia/Shanghai UTC+8）

> 本节是已撤销的临时调试记录，不是正式部署。该部署未经用户同意，已于 2026-11-17 撤除；正式安装只走 `install_protenix_service.sh`（装到 `/protenix_service`），见上节与 `README.md`。

当时的记录（仅留档）：这是用户级（非 root、非 `/etc`）release 常驻单元，安装前缀在 `/home/<user>/.local/share/protenix_service`，**不是**官方 v2 推理、不是经本单元新跑的 GPU 任务，也不是生产级或 HA 声明。

- 从 `c9cf591` 以 `mRunMode=release` 编译，工作目录读取 `conf/config.yaml`，不改本机 `example_files/config_local.yaml`（sha256 仍为 `684b906075c72cd76806cafd645bb7da9c6ac6b235550b5e77eaf15f0e31bf6c`）。
- 只绑定 `127.0.0.1`：JSON-RPC `18001`、MCP `18002`、WebSocket `18004`、gRPC `18005`、frontend `18006`。release 不加载 test_ui，`18003` 无监听。
- 主库 SQLite；未装 MySQL/Redis。`task_lifecycle_timeout_seconds=0`，`task_execute_retry_limit_enabled=false`，`cli_cfg.execute_timeout_seconds=0`（当时用 0 表示关闭；现已改为显式 `task_lifecycle_timeout_enabled: false` / `execute_timeout_enabled: false`）。`cli_cfg` 的 protenix/pxdesign `binary` 留空，Execute 拒绝启动进程，避免常驻后误跑 GPU。
- `auth_cfg.enabled=true`。Public `test` 成功；无凭证调用 `protenix` 为 `10004 permission denied`，未进入 Execute。邮件注册仍缺 Resend。
- `systemd-analyze --user verify` 退出码 0；先 `start`（当时 `disabled`）再 `restart`（主进程 PID 更换后 Public `test` 仍成功），然后 `enable`。当前 `enabled` 且 `active`。用户 linger 原本已是 yes，未改 ComfyUI。
- 回滚：`systemctl --user disable --now protenix_service.service`，删除 `~/.config/systemd/user/protenix_service.service` 后 `daemon-reload`；可选再删除安装前缀。原始记录：`tmp/handoff-followup/phase3-service/resident-systemd-20261116/`。

# 最新状态：官方 PXDesign 经 HTTP 的受控 preview GPU 设计（2026-11-16 19:18–19:26 Asia/Shanghai UTC+8）

本节补上此前仍缺的「官方 PXDesign 经 protenix_service HTTP 跑受控 preview 真 GPU 设计」。这是隔离 SQLite HTTP Bearer 夹具上的官方二进制 + 官方 `PDL1_quick_start.yaml` 证据，**不是** extended 长跑、官方 v2 推理、正式常驻 systemd 部署、模板 `policy/task` 通用超时重试，也不是科学质量或生产级声明。短脚本夹具不得冒充本轮官方推理。

- 官方包装命令来自干净发布包 `pxdesign_linux_arm64_release_v0.0.1.zip`（commit `7d208afe5509`，dirty=0），安装到临时前缀 `/home/<user>/pkg_accept_pxd_http/prefix`（约 37s），`WEIGHTS_REUSE_FROM` 硬链接复用仓库 `prefix/pxdesign` 权重，未改仓库 `prefix/` 或 `build_srcs`。入口：`/home/<user>/pkg_accept_pxd_http/prefix/bin/pxdesign-run`，状态：可运行。未覆盖本机 `config_local.yaml`（sha256 仍为 `684b906075c72cd76806cafd645bb7da9c6ac6b235550b5e77eaf15f0e31bf6c`）。`execute_timeout_seconds` 保持 0。既有 ComfyUI（pid 3727191，队列空、利用率 0%）未结束。
- 代码修复：官方 YAML 使用 `./examples/5o45.cif` 与 MSA 相对路径。`StageRelativeSidecars` 把这些资源拷到作业目录并保持原文路径，不改原文件。`task.artifacts` / `task.artifact` 只暴露 `output/` 与顶层 `run.log`，不再把暂存的 `examples/5o45.cif` 当成设计产物。
- 第一次官方 HTTP 运行（19:20:21–19:21:55）：任务 `eb207db1-667d-4a18-88be-7e1895987656`，JSON-RPC 受理为 queued，Policy 认领后官方 `pxdesign-run pipeline --preset preview --N_sample 2 --N_max_runs 1` 在 GPU 上执行；墙钟 1m33.218s，`done/success`，输出 5 个 CIF、无 ERR，GPU 利用率峰值 96%、功耗峰值 50.25 W。属主隔离与缺凭证/伪造 `ptxk_` 拒绝已覆盖。当时取件仍可能先碰到暂存输入 `examples/5o45.cif`，不能当作设计产物已取回。
- 修复后再跑（19:24 前后–19:26:14）：任务 `a5948988-9dbd-4ef8-9543-42588b4b79ed`，87.65s / 受理到完成 1m27.205s，`cif_count=4`、无 ERR。属主经 `task.artifacts` / `task.artifact` 取到 `output/design_outputs/PDL1_quick_start/orig_designed/rank_1.cif`（139419 字节，sha256 `af35fb5829c1306d23a78c79253e96c5e3b0e4eacbd9cbbb3689e1daa2504221`），内容不是输入靶标 5o45.cif。测试夹具关闭时 policy 有一条 `context canceled` 日志，是拆卸噪声，不是设计任务失败。`TestSQLiteHTTPOfficialPXDesignPreview` 两次均为 PASS。普通 `go test` 默认仍不跑模型。
- 页面：用独立 headless Chrome + 已有 playwright-core，打开调试页并本地载入第一次官方任务的 `passing-AF2-IG-easy/rank_1.cif`（138779 字节，sha256 `a31b291bf7d2423f48cfa3915846890c5c7e0825311d09b5bf77be3447e6df33`）。舞台显示 1538 原子 / 196 残基编号 / 194 条 Cα 连线，无超距警告。这是官方 HTTP 作业的真实产物在调试页上的结构展示，不是 live 历史列表取件，也不是伪造折叠动画。截图：`tmp/handoff-followup/phase4-official-pxdesign-page-20261116/shots/`。
- 原始记录：`tmp/handoff-followup/phase3-service/sqlite-http-official-pxdesign-20261116/` 与 `...-artifactfix/`（`tmp/` 不入库）。未宣称生产级或科学质量。

# 最新状态：Linux Chrome Three.js / WebGL 交互验收（2026-11-16 19:06 Asia/Shanghai UTC+8）

本节补上 `c90071d` 嵌入真实坐标 Three.js 舞台后，仍缺 Linux 真浏览器 WebGL 交互证据的缺口。这是短生命周期隔离夹具上的 Linux Google Chrome 点击证据，**不是**官方 PXDesign GPU 设计、官方 v2 推理、长期常驻部署或物理折叠回放，也不是 Playwright MCP / ego-browser。

- 浏览器层：`ego-browser` 仍不在 PATH；未改 `~/.cursor/mcp.json`，也未安装 Playwright MCP。按已授权路径，使用本机已有的 `playwright-core` 1.65.1 驱动已安装的 Google Chrome 157.0.8103.38（headless、独立上下文，`executablePath=/usr/bin/google-chrome-stable`，`--use-gl=angle --use-angle=swiftshader`）。不使用用户 Chrome 配置目录，不抢占桌面会话。实测 WebGL2 上下文可用，调试渲染器为 ANGLE / SwiftShader（Vulkan 1.3.0）。
- 第一次点击（19:03）失败：同源 hold 夹具只挂了 `/flow_debug.html` 与代理，没有提供 `/structure_stage.js`，页面回退兼容 Canvas，提示 `Failed to fetch dynamically imported module`。该截图保留在 `tmp/handoff-followup/phase4-threejs-browser-20261116/shots/99-failure.png`，不能当作 Three.js 通过。本轮把与正式 test_ui 相同的静态资源处理挂到 live protocol 夹具；`GET /structure_stage.js` 为 HTTP 200、`text/javascript`、584892 字节，且含 `createStructureStage`。
- 第二次点击（19:05:44–19:06:13，`result.json` `ok=true`）：同源启动后三维舞台就绪；八个协议探测芯片全部成功。经 JSON-RPC 历史点开短脚本成功任务 `6e28f679-9419-4a2a-9146-cee78cb9ab91`，取回 `output/pred.cif`（17899 字节，官方 20 残基烟测 CIF，sha256 `19ce6300c6e452f512d120117376d6b22c58f768d83ad1483451c6d6f859f3ac`），Three.js 舞台绘制 168 个真实原子、0 条 Cα 连线，并显示「19 处相邻 Cα 距离超出 2.5–4.5 Å，已断开；不能据此当作有效折叠」。HUD 标明「最终结构，非物理折叠」。`data-draw-calls=7`，`data-geometries=7`，`data-frame-ms=33.40`。
- 悬停显示「链 A / SER 16 / C (C) · 2.953, -2.474, 0.529 Å · 原始产物坐标」，与该烟测 CIF 中 SER 16 的 `C` 原子坐标一致。左键拖拽旋转后画面改变（与旋转前舞台截图 RMS 6.250），自动旋转按钮变为「继续旋转」；滚轮缩放画面改变（RMS 5.496）；重置视角与 Cα 主链示意切换仍留在 Three.js 舞台。窗口缩放后画布仍为现场 WebGL（978×558，draw_calls=8）。
- 本地打开官方示例（仅浏览器内解析，不上传，不能称为服务预测）：`2lwu.cif` 有 20 个 MODEL，从 MODEL 1 切换到 MODEL 2（均为 211 原子 / 14 条 Cα 连线，画面 RMS 4.798）；`7pzb.pdb` 4698 原子 / 6 条链，从全部链切换到链 A（1775 原子 / 226 条 Cα 连线，画面 RMS 18.909），并切换为按元素着色。
- 捕获到的 `127.0.0.1` 响应 15 个，全部 HTTP 200，其中包括作为 script 加载的 `/structure_stage.js`。无 page error。控制台仅有密码框未包在 form 中的 verbose 提示。签发的 `ptxk_` 文件权限 0600，验毕删除，未写入 `result.json`。
- 已测：`go test ./test_ui` 与 `go build` 退出码 0。原始记录：`tmp/handoff-followup/phase4-threejs-browser-20261116/`（SUMMARY.txt、result.json、shots/；不含密钥）。夹具为隔离 SQLite + 短脚本复制烟测 CIF；未跑 GPU 推理，未 enable 服务单元，未装 MySQL/Redis，`execute_timeout_seconds` 保持 0，未改 `build_srcs`、三仓、show_yeah，也未把旧 Canvas 截图当作本轮证据。
- 本轮未测 `prefers-reduced-motion`、强制 WebGL 上下文丢失、官方 PXDesign GPU 设计、未授权 v2 权重与推理，也未做正式常驻部署。仍无中间构象回放。

# 最新状态：纠正调试页与 README 过时的 v2 runtime 提示（2026-11-15 14:00 Asia/Singapore UTC+8）

本节补上上一轮已落地 `cli_cfg.protenix.version_runtimes` 后，调试页与 README 仍写「尚未完成独立 v1/v2 runtime 切换 / 实际调用仍是单一配置 binary」的过时表述。这是面向使用者的文案与页面测试对齐，**不是**官方 v2 推理、授权权重验收、官方 PXDesign GPU 设计、长期服务、Linux Chrome 再点击或生产级声明。

- `flow_debug.html` 在选择 v2 时仍显示警告，但改为说明：v2 按 `cli_cfg.protenix.version_runtimes.v2` 选择独立 runtime，不会回退到 v1 binary；未配置时请求会被拒绝。勾选 v2 或仅配置路径不能当成官方 v2 已跑通，仍缺授权权重。`README.md` 的版本边界同步更正。
- `TestFlowDebugPageAndCatalogIncludesArtifactMethods` 固定新提示，并禁止上述过时句子回到页面。
- 已测：`go test ./test_ui ./api/api_jsonRPC` 与 `go build` 退出码 0。官方烟测 CIF 的 node 解析仍为 168 原子 / 20 个 CA。
- 未改 runtime 选择逻辑、未把 `execute_timeout_seconds` 设为正数、未新造超时/重试/重连机制、未改 Task 契约。未装 MySQL/Redis，未跑 GPU，未启长期服务，未改本机 `config_local.yaml`（sha256 仍为 `684b906075c72cd76806cafd645bb7da9c6ac6b235550b5e77eaf15f0e31bf6c`），未改 `build_srcs`、三仓、show_yeah。模板远端仍为 `ebef2c6`，已 `fetch`/`ls-remote` 确认不是主动锁旧版。仍无 ego-browser / Playwright MCP。

# 最新状态：Protenix version 选择独立 runtime（2026-11-15 13:00 Asia/Singapore UTC+8）

本节补上 `arguments.version` 虽接受 v1/v2、却始终使用同一条 `cli_cfg.protenix.binary` 的缺口。这是结构化配置与占位脚本测试，**不是**官方 v2 推理、授权权重验收、官方 PXDesign GPU 设计、长期服务或生产级 runtime。

- 新增 `cli_cfg.protenix.version_runtimes`：按 `version` 选择独立 runtime，`version` 仍不进入 CLI 参数或 URL。`version` 缺省为 `v1`。`v1` 未在 `version_runtimes.v1` 给出非空路径时，回退到 `cli_cfg.protenix.binary`。`v2` 必须配置 `version_runtimes.v2.binary`，不会使用 v1 的 binary；未配置时返回 `protenix v2 CLI binary is not configured`，也不会为该请求创建作业目录。runtime 的 `extra_env` 若省略或为 null，沿用上级 `extra_env`；显式空映射表示不附加额外变量。
- `execute_timeout_seconds` 仍默认与示例为 `0`，未启用正数，未新造超时/重试/重连机制，未改 Task 契约。
- 已测：`TestVersionSelectsIndependentRuntime`、`TestV2DoesNotFallBackToV1Binary`；`go test ./ability/ability_protenix ./config ./ability/ability_task ./test_ui ./api/api_jsonRPC` 与 `go build` 退出码 0。官方烟测 CIF 的 node 解析仍为 168 原子 / 20 个 CA。
- 未装 MySQL/Redis，未跑 GPU，未启长期服务，未改本机 `config_local.yaml`（sha256 仍为 `684b906075c72cd76806cafd645bb7da9c6ac6b235550b5e77eaf15f0e31bf6c`），未改 `build_srcs`、三仓、show_yeah。模板远端仍为 `ebef2c6`，已 `fetch`/`ls-remote` 确认不是主动锁旧版。仍无 ego-browser / Playwright MCP。v2 仍缺授权权重，配置了 v2 runtime 路径也不等于 v2 已跑通。

# 最新状态：Execute 超时取消进程组（2026-11-15 10:59 Asia/Singapore UTC+8）

本节补上第三阶段仍缺的「执行超时」：在不改 Task 方法名和 `process_status` 枚举的前提下，用已有进程组取消路径限制单次 Execute 时长。这不是官方 GPU 长预测、长期服务、Linux Chrome 再点击或生产级超时策略。

- 新增结构化配置 `cli_cfg.execute_timeout_seconds`（当时示例与默认均为 `0` 表示不限制；现已改为显式 `cli_cfg.execute_timeout_enabled: false`，seconds 仅在 `true` 时生效且须为正整数；本机 `config_local.yaml` 未改）。正数到期后取消进程组，任务 `done` + `system_error`，`error_message=task execution timed out`。用户 `task.cancel` 仍落 `cancelled`。若任务在同一窗口内已经成功返回，仍记 `success`。
- 调试页对 `task.get` 返回的真实 `error_message` 加以展示（状态芯片与终态说明），仍不编造进度。
- 已测：`TestSQLiteHTTPExecuteTimeoutStopsProcessGroup` 在隔离 SQLite HTTP Bearer `ptxk_` 下，1 秒超时使挂起短脚本的包装壳与子进程退出，属主看到上述终态且 `cancel_requested` 不为真；同配置下 0.2 秒成功任务仍为 `success`。`go test ./ability/ability_task ./test_ui ./api/api_jsonRPC` 与 `go build` 退出码 0。官方烟测 CIF 的 node 解析回归仍为 168 原子 / 20 个 CA。
- 未装 MySQL/Redis，未跑 GPU，未启长期服务，未改本机 `config_local.yaml`（sha256 仍为 `684b906075c72cd76806cafd645bb7da9c6ac6b235550b5e77eaf15f0e31bf6c`），未改 `build_srcs`、三仓、show_yeah。模板远端仍为 `ebef2c6`，已 `fetch`/`ls-remote` 确认不是主动锁旧版。仍无 ego-browser / Playwright MCP，故未对本次改动再做 Linux Chrome 点击。v2 runtime 仍缺授权权重。

# 最新状态：失败/取消任务的真实产物取件（2026-11-15 09:58 Asia/Singapore UTC+8）

本节补上已完成但非 success 的任务无法取回真实日志或产物摘要的缺口。这不是 Linux Chrome 再点击、官方 GPU 设计、长期服务或生产级取件。

- Execute 在失败、取消或系统错误时仍会留下作业目录（例如 `run.log`）。此前结果摘要只在 success 时写入，`task.artifacts` 也就列不出这些文件。本轮在不改变方法名、所有权和目录禁锢的前提下，把已有摘要持久化并允许已完成非 success 任务取件。
- `task.get` 在任务 `done` 且有结果摘要时附 `result`（含 `job_dir` / `exit_code` / 日志路径等本机字段；这些路径不能直接当下载 URL）。
- 作业目录必须等于 `cli_cfg.work_root` + `task_id`。载荷里的外路径会被忽略，不会用来越权读文件。
- 调试页对失败/取消/系统错误终态也会列出 `task.artifacts`；有 CIF/PDB 才自动上舞台，否则可点读日志，不会把失败结果画成成功结构。取消后立即再跟踪当前任务。
- 已测：隔离 HTTP Bearer fixture 中 CLI exit 7 的任务 `process_status=system_error`，属主可列出并读取 `run.log`（内容为脚本写入的 `fixture_exit_7`）。`go test ./ability/ability_task ./test_ui ./api/api_jsonRPC` 与 `go build` 退出码 0。
- 未装 MySQL/Redis，未跑 GPU，未启长期服务，未改本机 `config_local.yaml`（sha256 仍为 `684b906075c72cd76806cafd645bb7da9c6ac6b235550b5e77eaf15f0e31bf6c`），未改 `build_srcs`、三仓、show_yeah。模板远端仍为 `ebef2c6`，已 `fetch`/`ls-remote` 确认不是主动锁旧版。仍无 ego-browser / Playwright MCP，故未对本次改动再做 Linux Chrome 点击。v2 runtime 仍缺授权权重。

# 最新状态：调试页舞台绑定当前任务（2026-11-15 09:02 Asia/Singapore UTC+8）

本节补上「跟踪或提交另一任务时，舞台仍可能继续显示上一任务原子」的缺口。此前 Linux Chrome 第一次点击已记录该现象并作废该次提交证据；本轮改正页面绑定，而不是放宽等待条件。这不是 Linux Chrome 再点击、官方 GPU 设计、长期服务或生产级前端。

- 提交、点击历史或手动跟踪另一 `task_id` 时，`resetTaskView` 先撤下上一任务的原子、产物表、进度和任务流程枢纽（协议探测枢纽保留），再轮询当前任务。
- `task.artifacts` / `task.artifact` 返回后若 `task_id` 已不是当前跟踪对象，结果会被忽略，不会把过期 CIF 画到新任务舞台上。
- 舞台只绘制 `stageTaskId` 与当前 `task_id` 一致的原子。页面仍禁止 `Math.random()` 与伪造进度。`168` 原子 / `20` 个 CA 回归未改。
- 未改 Task 契约、取件规则、show_yeah、`build_srcs` 或三仓。未装 MySQL/Redis，未跑 GPU，未启长期服务。

# 最新状态：调试页真实历史任务列表（2026-11-15 07:54 Asia/Singapore UTC+8）

本节补上调试页此前只把 `task.list` 用在协议探测、需手工粘贴 `task_id` 才能回顾历史的缺口。这不是 Linux Chrome 再点击、官方 GPU 设计、长期服务或生产级前端。

- `flow_debug.html` 增加「历史任务」列表。探测成功时用所选协议那一次真实 `task.list` 结果渲染；也可手动刷新，或在受理、终态、取消后按所选协议再拉一次。表格展示服务返回的创建时间、方法、`run_status`、`process_status`、后端 `progress` 和 `task_id`，点击一行复用已有「跟踪该任务」路径取回真实产物。该 key 下没有任务就空着，不编造历史或进度。
- 未改 Task 契约、取件规则或流程轨道语义。页面仍禁止 `Math.random()` 与伪造进度。`168` 原子 / `20` 个 CA 回归未改。
- 已测：`go test ./test_ui ./api/api_jsonRPC` 与 `go build` 退出码 0。未装 MySQL/Redis，未跑 GPU，未启长期服务，未改本机 `config_local.yaml`（sha256 仍为 `684b906075c72cd76806cafd645bb7da9c6ac6b235550b5e77eaf15f0e31bf6c`），未改 `build_srcs`、三仓、show_yeah。模板远端仍为 `ebef2c6`，已 `fetch`/`ls-remote` 确认不是主动锁旧版。仍无 ego-browser / Playwright MCP，故未对本次改动再做 Linux Chrome 点击。v2 runtime 仍缺授权权重。

---

# 最新状态：调试页真实流程轨道（2026-11-15 06:55 Asia/Singapore UTC+8）

本节按用户要求探索炫酷但真实的流程展示：只借鉴 show_yeah 的光纤、光点与枢纽准星，不改造该仓，也不用随机进度或伪造 CIF 冒充计算。这不是 Linux Chrome 再点击、官方 GPU 设计、长期服务或生产级前端。

- `flow_debug.html` 在真实状态区增加流程轨道。枢纽固定为探测、提交、queued、running、done、取件、结构；只有对应的真实事件发生才点亮（协议探测、受理、`task.get` 状态变化、`task.artifacts` / `task.artifact`）。光纤上的光点只表示这些事件的传递，进度条仍只反映后端 `progress`。
- 结构舞台在既有真实坐标、元素着色、CA 描线和入场之外，增加按链着色的 CA 连线（仍只按残基序号，不是化学键验证），以及悬停查看残基/原子名称与产物坐标。
- `parseCIF` 额外读取 mmCIF `label_asym_id` 与经典 PDB 链列，不改变既有 168 原子 / 20 个 CA / 坐标回归。页面仍禁止 `Math.random()` 与伪造进度。
- 已测：`go test ./test_ui ./api/api_jsonRPC` 与 `go build` 退出码见本轮记录。未装 MySQL/Redis，未跑 GPU，未启长期服务，未改本机 `config_local.yaml`，未改 `build_srcs`、三仓、show_yeah 或 Task 契约。模板远端仍为 `ebef2c6`，不是主动锁旧版。仍无 ego-browser / Playwright MCP，故未对本次视觉改动再做 Linux Chrome 点击。v2 runtime 仍缺授权权重。

---

# 最新状态：PXDesign 短脚本 HTTP 真任务（2026-11-15 05:55 Asia/Singapore UTC+8）

本节补上调试页选项此前标明的「pxdesign 本机 HTTP 真任务尚未重验」。这是隔离夹具上的短脚本任务流证据，**不是**官方 GPU 设计、长期服务、Linux Chrome 再点击，也不是 Playwright MCP / ego-browser，更不是生产级或科学质量声明。

- JSON-RPC HTTP：隔离 SQLite + 合法签发的 `ptxk_`，`pxdesign`（`input` / `dump_dir` / `preset=preview`）受理为 queued，Policy 认领后短脚本写出 `output/design.cif`，任务 `done/success`，`cif_count=1`、`has_err=false`、`exit_code=0`；属主经 `task.artifacts` / `task.artifact` 取到该相对路径。无凭证与伪造 `ptxk_` 被拒绝。非法 `preset` 的即时拒绝仍以既有 Execute 单测为准，本轮未改受理契约。
- test_ui `/api/proxy`：同一短脚本任务经实时 JSON-RPC / MCP / WebSocket / gRPC 的 `task.list` / `task.get` / `task.artifacts` / `task.artifact`，CIF 内容均为 `pxdesign_fixture_cif`（base64，kind=cif）。无凭证与伪造 key 拒绝提交。
- 调试页方法选项改为「pxdesign（短脚本 HTTP 已验，非正式 GPU 设计）」，避免继续写「尚未重验」或暗示官方设计已跑通。
- 已测：`go test ./test_ui ./api/api_jsonRPC` 与 `go build` 退出码 0。未装 MySQL/Redis，未跑 GPU，未启长期服务，未改本机 `config_local.yaml`（sha256 仍为 `684b906075c72cd76806cafd645bb7da9c6ac6b235550b5e77eaf15f0e31bf6c`），未改 `build_srcs`、三仓、show_yeah 或 Task 契约。模板远端仍为 `ebef2c6`，不是主动锁旧版。
- 本轮没有重复上一轮的 Linux Chrome 点击矩阵，也没有用官方 `pxdesign-run` 做设计推理。v2 runtime 仍缺授权权重。

---

# 最新状态：Linux Chrome 点击验收 /flow_debug.html（2026-11-15 04:57 Asia/Singapore UTC+8）

本节补上第四阶段「自包含调试页尚无 Linux 真浏览器点击证据」的缺口。这是短生命周期隔离夹具上的 Linux Google Chrome 点击证据，**不是**长期服务、GPU 预测、PXDesign HTTP 真任务，也不是 Playwright MCP / ego-browser，更不是生产级前端。

- 浏览器层：仍无 `ego-browser`；acceptance-host `~/.cursor/mcp.json` 仍只有 xjb-code，没有 Playwright MCP，未改该配置、未新装 MCP。本轮使用已安装的 Google Chrome 157.0.8103.38，经临时目录中的 `playwright-core` 以 headless、独立上下文驱动（`executablePath=/usr/bin/google-chrome-stable`），不使用用户 Chrome 配置目录。
- 夹具：同一源 test_ui 处理器（`/flow_debug.html`、`/api/config`、`/api/proxy`）加上回环 JSON-RPC / MCP / WebSocket / gRPC，隔离 SQLite，经 User API 登录并签发 `ptxk_`（凭证文件权限 0600，验毕删除，未写入结果文件）。短脚本 CLI 复制官方 20 残基烟测 CIF（sha256 `19ce6300c6e452f512d120117376d6b22c58f768d83ad1483451c6d6f859f3ac`），不跑 GPU。
- 第二次点击（收紧等待条件后）在页面上确认：同源启动并自动填入四协议地址；探测八个芯片全部成功（四种协议 Public `test` + 已填 key 的 `task.list`）；对已成功任务 `9dadad90-b3be-402b-846a-64007f415eed` 分别经 JSON-RPC / MCP / WebSocket / gRPC 跟踪并取件，每次列出 `output/pred.cif`（17899 字节）并绘制 168 个真实原子与 CA 描线，进度为后端上报 100；再经 MCP 提交新任务 `d7ddf46a-e407-4e63-a80f-223b4f6146cc`，跟进到 `run_status=done` / `process_status=success` / `progress=100`，产物目录对应该新 task_id，舞台再次解析 168 个原子。
- 第一次点击的提交等待过宽，截图时新任务仍是 queued，舞台原子来自上一任务，该次提交证据作废，保留在 `result-first-pass-too-loose-wait.json`。
- 捕获到的 `127.0.0.1` 响应均为 HTTP 200（页面、`/api/config`、`/api/proxy`）。凭证在代理 JSON 体内传递，不在外层 Authorization 头。控制台有一条未匹配到上述响应的 404 资源加载失败，以及密码框未包在 form 中的提示；无 page error。
- 原始记录：`tmp/handoff-followup/phase4-browser-click-20261115/`（SUMMARY.txt、result.json、shots/；不含密钥）。验毕临时端口已关，未 enable 服务单元，未改本机 `config_local.yaml`（sha256 仍为 `684b906075c72cd76806cafd645bb7da9c6ac6b235550b5e77eaf15f0e31bf6c`）。
- 测试辅助：live protocol fixture 补挂 `GET /api/config`，否则调试页不能走同源 `hasProxy` 启动路径；新增可选 `TestHoldLiveProtocolFixtureForBrowser`（需 `FLOW_DEBUG_HOLD=1`，默认 `go test` 会跳过）。`go test ./test_ui ./api/api_jsonRPC` 与 `go build` 退出码 0。
- 未改 `flow_debug.html` 产品代码、show_yeah、`build_srcs`、三仓或 Task 契约。PXDesign HTTP 真任务与 v2 runtime 仍未在本页重验。

---

# 最新状态：调试页按所选协议走真实任务流（2026-11-15 02:56 Asia/Singapore UTC+8）

本节补上第四阶段调试页此前只把提交、轮询、取件和取消写死在 JSON-RPC 上的缺口，仍**不是** Linux 真浏览器端到端验收，也不是生产级前端。

- `flow_debug.html` 增加「任务流协议」选择：JSON-RPC / MCP / WebSocket / gRPC。`protenix`/`pxdesign`、`task.get`、`task.artifacts`、`task.artifact`、`task.cancel` 都经 `callSelected` 走所选协议；功能名固定，版本和模型仍作为参数，不进 URL。gRPC 仍须经已有 test_ui `/api/proxy`，浏览器不能直连。
- 「探测协议」在已填 `ptxk_` 时，对四种协议各调一次 `task.list`（不提交新任务、不跑推理）。无 key 时仍只探测 Public `test`。
- 已测：`go test ./test_ui ./api/api_jsonRPC` 与 `go build` 退出码 0。页面回归继续锁定官方 mmCIF 解析与禁止随机进度。本轮未再跑 GPU，未改 `config_local.yaml`，未启动长期服务，未改 show_yeah、`build_srcs`、三仓或 Task 受理契约。
- 浏览器层仍缺失：本机无 `ego-browser`，Cursor `mcp.json` 仍只有 xjb-code，没有 Playwright MCP。按 web-browser-debug 未自行启动其他浏览器、未新装 MCP，因此仍没有 Linux 真浏览器点击验收，也没有在运行中的服务上点选四种协议做实调用。
- PXDesign HTTP 真任务与 v2 runtime 仍未在本页重验；`version=v2` 不能当成 v2 跑通。

---

# 最新状态：真实 mmCIF 结构展示与解析修正（2026-11-15 01:56 Asia/Singapore UTC+8）

本节补上第四阶段调试页对官方 Protenix CIF 的结构呈现，仍**不是** Linux 真浏览器端到端验收，也不是生产级前端或科学质量声明。

- `flow_debug.html` 的 `parseCIF` 在 `_atom_site` 循环内按 mmCIF 列解析。官方 Protenix 产物行虽然以 `ATOM` 开头，也走 mmCIF，不再误用 PDB 定宽列；经典 PDB `ATOM`/`HETATM` 仍可用。
- 舞台借鉴 show_yeah 的暗场、光晕与入场排布，但只绘制 `task.artifact` 解析出的真实坐标。没有原子时只显示等待态，不用随机点或动画百分比冒充计算。入场是把已解析坐标放到画面上；CA 连线只按残基序号，不是化学键验证。
- 回归：`testdata/sqlite_smoke_sample_0.cif` 是 2026-11-14 本机 v1 烟测产物副本（合成 20 残基，cycle=1/step=2，不代表科学质量）。`node testdata/parse_official_cif.mjs` 锁定 168 个原子、20 个 CA，以及第一条 N / 末条 OXT 坐标。`go test ./test_ui` 会运行该脚本。
- 浏览器层仍缺失：本机无 `ego-browser`，Cursor `mcp.json` 仍只有 xjb-code，没有 Playwright MCP。按 web-browser-debug 未自行启动其他浏览器、未新装 MCP，因此仍没有 Linux 真浏览器点击验收。
- 未改 show_yeah、`build_srcs`、三仓或 Task 受理契约，未装 MySQL/Redis，未跑 GPU，未改本机 `config_local.yaml`，未启长期服务。PXDesign HTTP 真任务与 v2 runtime 仍未在本页重验。

---

# 最新状态：第四阶段自包含任务流调试页（2026-11-15 01:04 Asia/Singapore UTC+8）

本节补上「独立 HTML 仅填 URL/API key 尚未完成」的过时边界，但**不是** Linux 真浏览器端到端验收，也不是生产级前端。

- 新增自包含页面 `protenix_service/test_ui/flow_debug.html`，由 test_ui 以 `GET /flow_debug.html` 提供。启用 `test_ui_cfg` 后打开 `http://127.0.0.1:<test_ui-port>/flow_debug.html`，填写服务 URL 与 `ptxk_` API key。
- 页面按真实任务流调用 `protenix`（或显式选择的 `pxdesign`）→ `task.get` 轮询 → `task.artifacts` / `task.artifact`。进度条只显示后端 `progress`，CIF/PDB 原子只从取回的产物解析；没有原子就空着，不用随机点或动画百分比冒充计算。
- 若页面位于 test_ui 同源，则经已有 `/api/proxy` 探测 JSON-RPC / MCP / WebSocket / gRPC（不改 API 端口 CORS，也不放宽门禁）。gRPC 无法在浏览器里直连。
- 已测：`go test ./test_ui ./api/api_jsonRPC` 与 `go build` 退出码 0。`/api/config` 方法表包含 `protenix` / `pxdesign` / `task.get` / `task.artifacts` / `task.artifact`。产物读写仍以既有隔离 HTTP fixture 为准，本轮未再跑 GPU，未改 `config_local.yaml`，未启动长期服务。
- 浏览器层：本机无 `ego-browser`；本自动化会话与 acceptance-host 的 Cursor `mcp.json` 均未连接 Playwright MCP（仅有 xjb-code）。按 web-browser-debug，两层都不可用时不自行启动其他浏览器，也未新装 MCP。因此没有 Linux 真浏览器点击验收。
- 未改 show_yeah、`build_srcs`、三仓或 Task 受理契约。PXDesign HTTP 真任务与 v2 runtime 仍未在本页重验；`version=v2` 不能当成 v2 跑通。

---

# 最新状态：受控产物取件（2026-11-15 00:04 Asia/Singapore UTC+8）

本节补充「尚无浏览器取件 API」的过时边界。`task.get` 的本机路径仍不可直接 fetch；属主可通过 `task.artifacts` / `task.artifact` 列出并读取隔离作业目录内允许的产物。

- 新方法走统一 `tools/call`，功能名固定，不放进 URL。非 Public，需 `Authorization: Bearer ptxk_…`（或同等已准入凭证）。
- 作业根目录必须等于配置的 `cli_cfg.work_root` + `task_id`；只返回相对路径；排除 `input/`；允许 `.cif/.pdb/.json/.log/.txt`；不跟随符号链接；单文件 32MiB。
- 已测：隔离 HTTP fixture（短脚本写 CIF/JSON，不跑 GPU）属主列出并成功读取 CIF；无凭证、伪造 `ptxk_`、其他用户、路径穿越、输入目录与非允许扩展均拒绝。`go test ./ability/ability_task ./api/api_jsonRPC`、定向 `-race` 与 `go build` 通过。未把官方 20 残基 CIF 再跑一遍取件，也未完成自包含 HTML / test_ui 浏览器验收。

# 最新状态：SQLite 服务接线（2026-11-14 UTC+8）

本节覆盖后文历史切片「必须启用 MySQL / 缺 Resend 不能推进算法服务 / 不接 running 取消」的过时结论。旧日志仅为历史，不是现行约束。

- 已 `git pull --ff-only` 四仓。远端 main 实际仍是模板 `ebef2c6`、xjb_code `c11c797`、xjb_coding `e249edf`、父仓起始 `82e8eb5`；不是故意锁旧版。模板存储支持 SQLite，但 Task 仍调用 MysqlDB；xjb_code Task 已使用 GormDB。本实例最小迁移主库，不改三仓。
- 只修改服务及关联文档，不改 `build_srcs`，不安装 MySQL/Redis，不读取或提交本机秘密配置。
- SQLite：持久受理、单条条件 UPDATE RETURNING 认领、Policy 接线；24 任务/8 Worker，每条 Execute 一次。
- 恢复：SQLite close/reopen，已认领孤儿重排后执行成功；持久取消孤儿直接 cancelled。另以编译后的真实服务，在临时 systemd KillMode=control-group 下 SIGKILL 主进程：旧 wrapper/child 已清理，再启动新主进程后同 task_id 恢复为 done/success（短脚本，不是 GPU）。单 daemon，裸 SIGKILL/GPU 恢复和多实例 HA 未验。
- 鉴权：隔离 SQLite fixture 经 User API → 正常 HTTP 登录 → session 签发 `ptxk_` → 标准 Bearer 受保护调用。没有关闭门禁、伪造身份或改注册逻辑；fixture 不是生产账户，无需接入邮件服务。
- HTTP 所有权：另一 fixture 用户的 get/cancel 均拒绝且原任务继续；queued 取消落库；无凭证与伪造 ptxk_ 均拒绝。
- HTTP 故障/取消：CLI 退出 7 不再误判成功；running cancel 返回 cancelling，父子进程退出后终态 cancelled，另一任务完成。普通测试使用明确短脚本，不冒充模型结果。
- `policy_cfg.max_workers` 可设绝对上限；单 GPU 示例为 1。
- 原生 HTTP 实测：非法 JSON（上游 exit 0）28.872 秒后 system_error；合成 20 残基 v1，cycle=1/step=2/sample=1，39.051 秒，exit=0、1 个 CIF、无 ERR，task=`a30d64bc-80b7-40c7-87fd-c14fcdee3938`。整个 opt-in 测试 68.253 秒。只证明链路，不代表科学质量。
- 原生推理使用显式 opt-in `TestSQLiteHTTPOfficialInference`，普通测试默认不跑模型。

show_yeah 数据契约与浏览器取件边界：`protenix_service/docs/show_yeah_data_contract.md`。

systemd 恢复证据：`tmp/handoff-followup/phase3-service/sqlite-systemd-restart-20261114/result.json`，task `66f41d6b-e068-4dc2-942e-b066952519b9`，主 PID 2386665 → 2386709，旧组 2386702/2386704 清理，18301–18306 验毕关闭；临时 unit 已停止，未 enable。全包 go test、go build 与定向 -race 测试均通过。

原始记录：`protenix_service/tmp/sqlite-*.log`。编译、HTTP fixture、原生模型、SIGKILL 恢复为不同证据，不混报。

---

## 以下为历史记录（旧阻塞以上文为准）

# 第三阶段服务验收

## 队列/缓存/限流/重启恢复诊断（2026-11-14 04:03 Asia/Singapore）

在不改服务代码、不改 `build_srcs`、不改三仓、不装 MySQL/Redis、不改 Task 契约、不跑 GPU、不改本机 `config_local.yaml` 的前提下，对照模板已有实现与现有单元测试，诊断第三阶段仍未端到端验收的「持久异步队列、缓存、重启恢复、限流取消超时」。未重复 JSON-RPC/MCP/WebSocket/gRPC 门禁矩阵，未启动服务，未 enable systemd。本机 `config_local.yaml` 的 sha256 仍为 `684b906075c72cd76806cafd645bb7da9c6ac6b235550b5e77eaf15f0e31bf6c`（`auth_cfg.enabled=false`，`email.api_key`/`from` 为空，mysql/redis 均未启用）。桌面 Cursor worker 仍挂在既有仓库，不是本切片。

原始记录：`tmp/handoff-followup/phase3-service/policy-queue-cache-diagnosis/`（不含密钥）。

### 本机条件

| 检查 | 结果 |
| --- | --- |
| 三仓与父仓 | 均与 `origin/main` 同步且工作区干净；三仓仍为约定提交 `ebef2c6` / `c11c797` / `e249edf` |
| MySQL / MariaDB | 不在 PATH，服务未 active，无对应发行包 |
| Redis | 不在 PATH，无对应发行包 |
| CPU | `nproc=20` |
| 工具链 | `GOTOOLCHAIN=auto`，本轮测试使用 go 1.26.10 linux/arm64 |

### 单元测试（不连外部库、不启服务）

`go test ./policy ./policy/policy_config ./ability/ability_task ./storage ./config -count=1 -timeout 120s` 退出码 0。

| 包 | 结果 |
| --- | --- |
| `policy` | ok，0.014s；`TestPolicyStopInterruptsPollingWait`、`TestPolicyMaintenanceDrain` 通过 |
| `policy/policy_config` | ok，0.003s；`TestCurrentMaxWorkers` 在缺省、非法与 `workers_scaller=5` 下均等于 `NumCPU() × 倍率` |
| `ability_task` | ok，0.256s；`TestTaskRejectsSqliteWithoutMysql` 再次确认无 MySQL 时受理/执行失败，且任务不写入 SQLite |
| `storage` | ok，0.382s |
| `config` | ok，0.032s |

### 代码对照结论

| 第三阶段项 | 模板现有实现 | 本机可验收边界 |
| --- | --- | --- |
| 持久异步队列 | Task 受理、认领、查询、取消均走 `storage.MysqlDB`；认领文档要求 MySQL 8.0+ `FOR UPDATE SKIP LOCKED` | 无 MySQL 时 HTTP 异步路径进不了 Execute。未装 MySQL，也未把 Task 改走 SQLite |
| 重启恢复 | `policy` 仅在 `MysqlDB` 成功时调用 `RequeueOrphanedTasks`，把本进程 in-flight 之外的 `running` 任务重置回 `queued` 后重放输入。无 MySQL 时该分支跳过 | 没有端到端杀进程再恢复的证据 |
| 缓存 | 可选 Redis 存储引擎，示例配置 `enabled: false`。`ability/`、`api/`、`common/` 无 `storage.Redis` / `RedisDatabase` 调用 | 没有预测/设计结果缓存，也没有 Redis 连接验收。未安装或启用 Redis |
| 限流 | 异步并发上限 = `policy_cfg.workers_scaller` × `NumCPU()`。示例配置倍率为 5 时，本机计算上限为 100。文档写明普通 API 不受该名额影响。另有验证码 `hourly_send_limit` | 并发上限只有公式与单元测试，没有带队列的端到端打满证据。真实发码限流仍缺 Resend 凭证 |
| 取消/超时 | `task.cancel` 只取消 `queued`；Worker 对已认领任务使用 `context.WithoutCancel`。进程组取消与 `cancel_grace_seconds` 见既有 `cli_proc` 切片 | 本切片不接执行中取消，不改 Task 契约 |

### 仍然有效的边界

- 真实注册/登录与签发 `ptxk_` 仍缺 Resend 的 `email.api_key` 与 `from`。不要使用用户 Gmail。
- 无 MySQL 时不能验收持久队列、重启恢复与异步并发上限的端到端行为。
- 不宣称生产级队列、缓存、限流或恢复。本切片不是第四阶段。

---

## gRPC APIService.Call 门禁验收（2026-11-14 03:01 Asia/Singapore）

在不改服务代码、不改 `build_srcs`、不改三仓、不装 MySQL、不改 Task 契约、不跑 GPU、不把邮件密钥写入仓库的前提下，临时把忽略文件 `example_files/config_local.yaml` 的 `auth_cfg.enabled` 设为 `true`，SQLite 改到隔离库 `./tmp/grpc-call-accept/protenix_service.db`，复用第七轮已构建的 `protenix_service` 二进制（2026-11-14 01:56，未重建），以 Debug 模式短时启动服务（`127.0.0.1:18001`–`18006`）。用仓库外的一次性 Go 客户端（`APIService` 已生成 stub：`github.com/0xdevelop/protenix_service/api/api_grpc/protobuf`）对 `127.0.0.1:18005` 实际调用 `APIService.Call`。本机无 `grpcurl`，未安装系统包，也未启用 systemd。验完已恢复原配置（`enabled: false`、原库路径，sha256 与改前一致），未留下进程、监听端口或含密钥的备份。桌面 Cursor worker 仍挂在既有仓库，不是本切片。

gRPC 元数据键使用 `authorization`（小写；gRPC/HTTP2 元数据键大小写不敏感，服务端 `grpcIncomingMetadata(ctx, "authorization")` 读取后交给 `WithBearerToken`，载荷与 HTTP `Authorization` 头相同，值为 `Bearer …` 或空）。`CallRequest.method` 为 `tools/call`，业务方法名在 `params.name`。

原始记录：`tmp/handoff-followup/phase3-service/grpc-call/`（结果已脱敏，不含密钥；一次性客户端与脚本也不进仓）。

### 同进程核对

| 检查 | 结果 |
| --- | --- |
| 监听 | `127.0.0.1:18001`–`18006` 均在听；gRPC 约 0.6s 后就绪 |
| JSON-RPC `POST http://127.0.0.1:18001/` Public `test` | HTTP 200，`isError=false`，`this is test method, request is success`（14ms）。与第七轮同一套临时门禁配置 |

### gRPC `APIService.Call`（`127.0.0.1:18005`，明文）

传输层均成功（gRPC status OK）；业务结果在统一 `CallToolResult` 里（`isError` / `error_code`）。受保护方法耗时约 1ms，服务日志只见方法名，无 `Execute` / `cli_proc` / `storage_mysql is not enabled` / `protenix-run`，未进入 Execute。

| 调用 | 结果 |
| --- | --- |
| Public `test`，无凭证 | `isError=false`，`this is test method, request is success` |
| Public `test`，伪造 JWT `authorization: Bearer …` | 同样成功；Public 方法不因假凭证失败 |
| Public `test`，伪造 `ptxk_` Bearer | 同样成功 |
| 受保护 `protenix` / `pxdesign` / `task.list` / `auth.jwt_token.check`，无凭证 | `error_code=10004` `permission denied`，未进入 Execute |
| 上述四个受保护方法，伪造 JWT 或伪造 `ptxk_` | 均为 `10004` `permission denied`，未进入 Execute |

### 仍然有效的边界

- 真实注册/登录仍缺 Resend 的 `email.api_key` 与 `from`。本机常驻 `config_local.yaml` 因此保持 `auth_cfg.enabled=false`。没有签发真实 `ptxk_`，也没有成功的登录 session。
- 无 MySQL 时，即使通过门禁，HTTP 异步受理仍不会进入 `Execute`。
- `task.cancel` 仍只取消 queued。未改模板 Task 契约，未装 MySQL，未跑 GPU。
- 本切片只补第七轮留下的 gRPC `Call` 缺口，不是第四阶段，也不宣称生产级认证或全部安全。

---

## auth 门禁启用后的注册/登录路径（2026-11-14 01:56–01:57 Asia/Singapore）

在不改 `build_srcs`、不改三仓、不装 MySQL、不改 Task 契约、不跑 GPU、不把邮件密钥写入仓库的前提下，临时把忽略文件 `example_files/config_local.yaml` 的 `auth_cfg.enabled` 设为 `true`，SQLite 改到隔离库 `./tmp/auth-login-accept/protenix_service.db`，以 Debug 模式短时启动服务（`127.0.0.1:18001`–`18006`），验证门禁与注册/登录前置路径。验完已恢复原配置（`enabled: false`、原库路径），未留下进程或监听端口，未 enable systemd。桌面 Cursor worker 仍挂在既有仓库，不是本切片。

本机该文件的 `auth_cfg.email.api_key` 与 `from` 均为空；邮件通道当前只支持 `resend`。因此不能完成真实发码、注册、登录后再调受保护方法。没有伪造邮件供应商，也没有为此改模板契约。

原始记录：`tmp/handoff-followup/phase3-service/auth-login/`（结果已脱敏，不含密钥）。

### 构建与单元测试

| 检查 | 结果 |
| --- | --- |
| `go test ./api/api_auth/... ./ability/ability_user ./config` | 退出码 0；`api_auth_api_key` 1.384s、`api_auth_bridge` 0.008s、`config` 0.020s；其余子包无测试文件 |
| `go build -o protenix_service .` | 退出码 0，约 4.4s |

### JSON-RPC（`POST http://127.0.0.1:18001/`）

下列调用的 HTTP 状态均为 200，业务结果在统一 `CallToolResult` 里（`isError` / `error_code`）。

| 调用 | 结果 |
| --- | --- |
| Public `test`，无凭证 | `isError=false`，`this is test method, request is success`（14ms） |
| Public `test`，携带伪造 `Authorization: Bearer` | 同样成功；Public 方法不因假凭证失败 |
| 受保护 `protenix` / `pxdesign` / `task.list` / `auth.jwt_token.check`，无凭证 | `error_code=10004` `permission denied`，未进入异步受理或 Execute |
| 受保护 `protenix`，伪造 JWT 或伪造 `ptxk_` | 均为 `10004` `permission denied` |
| Public `auth.verify_code.send.email`（`auth-accept@example.invalid`） | `error_code=10005` `verification code delivery failed`。服务日志：`auth_cfg.email.api_key is empty`，随后 `auth operation failed: load email config`。响应不回传缺键细节 |
| Public `auth.register`（虚构验证码 `000000`） | `error_code=10003` `invalid arguments` |
| Public `auth.login.email`（未知邮箱+密码） | `error_code=10004` `permission denied`，未暴露账户是否存在 |
| `name=/v1/protenix` | `error_code=10001` `method not found` |

### 其他协议

| 检查 | 结果 |
| --- | --- |
| MCP `POST http://127.0.0.1:18002/`（不是 `/mcp`），带 `Mcp-Protocol-Version: 2026-07-28` 等握手后请求头 | Public `test` 成功；`protenix` 无凭证返回 `10004`。此前误打 `POST /mcp` 得到空 body，不能当作验收 |
| WebSocket `ws://127.0.0.1:18004/`，`Origin: http://127.0.0.1:18004` | 握手 101，Public `test` 成功 |
| 同一 WebSocket，`Origin: http://127.0.0.1`（无端口） | 握手 403；日志：`Origin "127.0.0.1" is not authorized for Host "127.0.0.1:18004"`。配置允许 `127.0.0.1:*` / `localhost:*`，无端口的 Origin 不匹配 |
| test_ui `GET http://127.0.0.1:18003/` | HTTP 200，`text/html` |
| frontend `GET http://127.0.0.1:18006/` | HTTP 200，`text/html` |
| gRPC `127.0.0.1:18005` | 端口在听；本机无 `grpcurl`，未做 `APIService.Call` 实测 |

test_ui / frontend 本切片只验页面可打开，没有通过页面完成一次带登录的真实方法调用。这不是第四阶段交付。

### 仍然有效的边界

- 真实注册/登录仍缺 Resend 的 `email.api_key` 与 `from`。本机常驻 `config_local.yaml` 因此保持 `auth_cfg.enabled=false`，以免在无邮件配置时让后续未认证探测误判。
- 无 MySQL 时，即使通过门禁，HTTP 异步受理仍不会进入 `Execute`。
- 没有签发真实 `ptxk_` API key，也没有成功的登录 session。不宣称生产级认证或全部安全。
- 未改模板 Task 契约，未装 MySQL，未跑 GPU。

---


## 官方 CLI 经 Execute 的短命令与故障输入（2026-11-14 00:55–00:57 Asia/Singapore）

在不改 `build_srcs`、不改三仓与仓库 `prefix/`、不装 MySQL、不改 Task 契约、不跑 GPU 长预测的前提下，用 7d208af 干净发布包在临时前缀安装官方包装命令，并把 `cli_cfg.*.binary` 指到真实 `protenix-run` / `pxdesign-run`，直接调用 `Execute`。未改本机 `config_local.yaml`，未启动 systemd。桌面 Cursor worker 仍挂在既有仓库，不是本切片。

发布包：`build/upload_tmp_dir/protenix_linux_arm64_release_v0.0.1.zip` 与同目录 `pxdesign_linux_arm64_release_v0.0.1.zip`（`BUILD_INFO.commit=7d208afe550972486b35985cb1de2a5377b85cf5`，`dirty=0`）。临时目录 `/home/<user>/pkg_accept_cli`，`WEIGHTS_REUSE_FROM=/home/<user>/workspace/protenix_build/prefix`。原始记录：`tmp/handoff-followup/phase3-service/official-cli-execute-result.txt`。开始时 GPU 利用率 0%，本机 ComfyUI 约 170MiB 驻留，未结束该进程。

### 安装与帮助

| 检查 | 结果 |
| --- | --- |
| Protenix 安装前 status | rc=1，未安装 |
| `PROTENIX_PREFIX=... WEIGHTS_REUSE_FROM=... install_protenix.sh install` | rc=0，墙钟 49.094s；版本 `v0.0.1-7d208afe5509`，状态：可运行 |
| PXDesign 安装前 status | rc=1，未安装 |
| `PXDESIGN_PREFIX=... WEIGHTS_REUSE_FROM=... install_pxdesign.sh install` | rc=0，墙钟 38.969s；版本 `v0.0.1-7d208afe5509`，状态：可运行 |
| `protenix-run pred --help` | rc=0，1.648s，无 CIF |
| `pxdesign-run pipeline --help` | rc=0，0.065s，无 CIF |
| 仓库 `prefix/` 快照 | 安装、试跑前后一致 |
| `uninstall --purge` | 两个前缀 rc=0，临时目录已删 |

### 官方包装命令直接试跑

| 检查 | 退出码 | 墙钟 | CIF / ERR 文件 | 说明 |
| --- | --- | --- | --- | --- |
| Protenix 缺输入文件 | 1 | 1.619s | 0 / 0 | 不是 CLI 参数校验失败；日志写了 infer 启动后报 `Can not read a special file` |
| PXDesign 缺输入文件 | 2 | 0.039s | 0 / 0 | Click：`--input` 文件不存在 |
| Protenix 非法 JSON | 0 | 30.343s | 0 / 0 | 先初始化环境并加载 `protenix_base_default_v1.0.0.pt`，再报 JSON 解析失败。包装命令只在 `ERR/` 非空时改退出码为 3，本例仍为 0 |
| PXDesign 非法 YAML | 1 | 7.994s | 0 / 0 | `ValueError: Error parsing YAML file: mapping values are not allowed here` |
| 非法输入原文件 | — | — | — | 内容与 mtime 均未变 |

直接试跑结束后 GPU 利用率仍为 0%。非法 JSON 虽然不是长预测，但会加载权重，约 30s。

### 经 Execute 调用（不走 HTTP）

无 MySQL，HTTP 异步受理仍不会进入 `Execute`，本切片直接调 `Execute`。`version=v1` 只作方法参数。

| 检查 | 结果 |
| --- | --- |
| Protenix / PXDesign 缺必填 `input` | `Execute` 返回 `invalid arguments`，未启动进程（17ms / 3ms） |
| 输入路径不存在 | 启动进程前失败：`input path is not accessible`（0s） |
| Protenix 非法 JSON | argv 为 `protenix-run pred --input <隔离副本> --out_dir <作业 output/>`，**不含** `version`；墙钟 30.65s；`exit_code=0`，`cif_count=0`，`has_err=true`，`cancelled=false`；原文件未改 |
| PXDesign 非法 YAML | argv 为 `pxdesign-run pipeline --input <隔离副本> --dump_dir <作业 output/> --preset preview`；墙钟 3.27s；`exit_code=1`，`cif_count=0`，`has_err=false`；原文件未改 |

说明：`has_err=true` 只表示输出目录中存在名为 `ERR` 的目录，即使其中没有文件。官方包装命令只在 `ERR/` 非空时把退出码改为 3。本例 Protenix 非法 JSON 仍是退出码 0、无 CIF，必须同时看退出码、CIF、ERR 和运行日志。

探针里 `BuildArgvForTest` 与 `Execute` 会各自生成 task id，因此打印出的 argv 作业目录与 `payload.job_dir` 不是同一次调用；这不影响「version 不进 CLI」的结论。缺必填 `input` 时，`Execute` 先校验失败；探针额外调用的 `BuildArgvForTest` 不走该校验，空路径被解析为服务工作目录，并因拒绝拷贝 `logs/` 下符号链接而报错。这不是 HTTP 或 `Execute` 受理路径。

### 仍然有效的边界

- 无 MySQL 时 HTTP 异步受理仍为 `storage_mysql is not enabled`，没有端到端 HTTP→推理证据。
- 模板 `task.cancel` 仍只取消排队任务；执行中取消须另改契约，本切片不做。
- 本切片没有成功的结构预测或设计产物，不宣称生产级推理或全部安全。原生结果不能只看出时码。
- Protenix v2 缺授权权重，本地不能宣称 v2 跑通。

---

## CLI 接线与进程组取消（2026-11-13 23:56 Asia/Singapore）

在已提交的 `protenix_service` 骨架上接线命令组装与进程组跑步器。未改 `build_srcs`、未改三仓、未改模板 Task 契约、未安装 MySQL、未跑 GPU、未把本机 `config_local.yaml` 指向真实推理二进制。

原始测试输出：`tmp/handoff-followup/phase3-service/cli-proc-ability-test.log`、`config-test.log`。

### 方案与实现

- 新增 `cli_proc`：`Setpgid` 启动命令；context 取消时向整个进程组发 SIGTERM，超时后再发 SIGKILL。包装壳先退出而同组子进程仍在时，`Run` 会回收残留成员。
- 结构化配置 `cli_cfg`（`config/cli_config.go`，已写入 `example_files/config_example.yaml` 与 `generateDefaultConfig`）。`binary` 为空则 `Execute` 拒绝启动进程，不猜安装路径。
- `protenix` / `pxdesign` 的 `Execute` 按 CLI 长选项组装 argv；`version` 不进入命令行。输入拷贝到 `work_root/<task_id>/input/`，输出写到同任务 `output/`，原输入内容与 mtime 不变。
- 结果附带退出码、是否取消、`cif_count`、`has_err`。原生成功不能只看退出码。

### 实测（短命令，非 GPU）

| 检查 | 结果 |
| --- | --- |
| `go test ./cli_proc ./ability/ability_protenix ./ability/ability_pxdesign ./ability/ability_task ./config` | 退出码 0 |
| 取消整组 | `TestCancelSignalsWholeProcessGroup`：包装壳与子进程都退出 |
| 只向包装壳发 SIGTERM | `TestSignalWrapperOnlyLeavesChildRunning`：子进程仍在，复现此前 PXDesign 取消边界 |
| 包装壳被杀后由 Run 回收 | `TestRunReapsLeftoversWhenWrapperDies`：残留子进程被回收 |
| 输入隔离 | `TestStageInputCopiesAndLeavesOriginalUnchanged`、`TestBuildArgvOmitsVersionAndStagesInput` |
| 未配置 binary | `Execute` 返回 `CLI binary is not configured` |
| 配置占位脚本 | dummy `Execute` 退出码 0，并能报告 CIF；context 取消时进程停止 |
| 无 MySQL 的异步受理 | 仍为 `storage_mysql is not enabled`，HTTP 路径不会进入 Execute |
| `go build -o protenix_service .` | 退出码 0 |

### 仍然有效的边界

- 模板 `task.cancel` 只取消 `queued` 任务，执行中任务不可取消。Worker 对已认领任务使用 `context.WithoutCancel`。要把进程组取消接到 `task.cancel` 或停机信号，需要另行决定并改契约，本切片不做。
- 无 MySQL 时服务受理失败，因此没有端到端 HTTP→推理证据。真实 `cli_cfg.*.binary` 的短命令与故障输入见上文 2026-11-14 切片。
- 不宣称生产级取消或全部安全。

---

# 第三阶段服务骨架验收（本切片）

记录时间：2026-11-13 23:03 Asia/Singapore (UTC+8)  
机器：acceptance-host  
基于父仓 `7d208afe550972486b35985cb1de2a5377b85cf5` 新增本目录与文档  
模板仓：`/home/<user>/workspace/project_template_go` 停在 `ebef2c695bf1d4667a92b54100f9f158bda6ce0d`，工作区干净，前缀仍为 `key_`。  
本切片未改 `build_srcs`、未改三仓、未跑 GPU、未安装 MySQL。

原始命令输出在被忽略目录：`tmp/handoff-followup/phase3-service/`。

## 实例化

- 禁止从 GitHub `main` 浅克隆。将模板 `new_project.sh` 复制到 `tmp/handoff-followup/phase3-service/new_project_local.sh`，改为从本地模板仓按钉定提交复制。
- 在空目录 `/home/<user>/workspace/protenix_build/protenix_service/` 执行（事先不放 LICENSE/README，避免脚本误用父仓文件）：

```bash
bash tmp/handoff-followup/phase3-service/new_project_local.sh github.com/0xdevelop/protenix_service ptxk_
```

- 退出码 0。独立 module：`github.com/0xdevelop/protenix_service`。`APIKeyPrefix = "ptxk_"`。服务目录无第二份 LICENSE。实例化后模板仓仍干净、仍为 `key_`。
- 工具链：`GOTOOLCHAIN=auto`，入口 `/home/<user>/workspace/_gotoolchain_go125/go/bin/go`（1.25.3，按 go.mod 拉 1.26.10）；`protoc` 与插件复用模板仓 `tmp/handoff-acceptance/tools/`，未新装系统包。

## 构建

在 `protenix_service/` 内：

- `./gen_proto.sh` 退出码 0
- `./gen_frontend.sh` 退出码 0（官方脚本 + 本机 Bun 1.4.4）
- `./gen_test_ui.sh` 退出码 0
- `./gen_api_docs.sh` 退出码 0，写出 21 个方法；`docs/api_methods.md` 含 `# 7. protenix`、`# 8. pxdesign`，版本/模型/preset/输入输出在 arguments / InputSchema，没有 `/v1/protenix` 这类路径
- `go build -o protenix_service .` 退出码 0，二进制 `/home/<user>/workspace/protenix_build/protenix_service/protenix_service`（已忽略，不提交）

参数名对齐本机 CLI 帮助：`tmp/handoff-followup/phase3-service/protenix-pred-help.txt`（`LAYERNORM_TYPE=torch` 调用 prefix venv）、同目录 `pxdesign-pipeline-help.txt`。

## 测试

- `go test ./ability/ability_protenix ./ability/ability_task` 退出码 0。日志：`tmp/handoff-followup/phase3-service/go-test-ability.log`
- `protenix` / `pxdesign` 注册为受保护的 `Async: true` 方法。无 MySQL 时经 `APIExecuter` 受理失败，错误为 `storage_mysql is not enabled`（`tmp/handoff-followup/phase3-service/async-accept-error-print.log`）。任务不会写入 SQLite。
- Execute 在参数合法时返回「尚未接线到原生 CLI」，缺必填或非法 `version`/`preset` 时返回 invalid arguments。本切片未调用 `protenix-run pred` / `pxdesign-run pipeline`。

## systemd 与短时启停（已撤销的临时调试记录）

> 以下用户级单元的短时启停是早期临时调试记录；单元文件现已恢复为模板的系统级写法（`/etc/systemd/system`、`User=root`、`WorkingDirectory=/protenix_service`），正式安装只走 `install_protenix_service.sh`。

- 当时的用户单元：`protenix_service/example_files/protenix_service.service`（`Type=simple`，无 `User=root`，`WantedBy=default.target`，ExecStart/WorkingDirectory 指向本机工作副本）。
- `systemd-analyze --user verify example_files/protenix_service.service` 退出码 0。
- 验收时把单元临时放到 `~/.config/systemd/user/`，`systemctl --user start`（未 enable）。`systemctl --user is-enabled` 为 `disabled`。
- 启动后 127.0.0.1 监听：JSON-RPC `18001`、MCP `18002`、test_ui `18003`、WebSocket `18004`、gRPC `18005`、frontend `18006`。证据：`listen-ports.txt`、`systemd-status-start.txt`。
- 验完 `systemctl --user stop` 退出码 0，状态 `inactive`，上述端口已关闭；随后删除临时用户单元并 `daemon-reload`，`example_files` 中的单元保留。未留下 enabled 且失败的常驻服务。

本机验收 `config_local.yaml`（已忽略，不提交）把端口改为 `18001`–`18006`，API 与 test_ui/frontend 均绑定 `127.0.0.1`。为在无邮件注册的情况下探测 Async 受理，该本地文件将 `auth_cfg.enabled` 设为 `false`。可提交的 `config_example.yaml` 仍为默认端口与 `auth_cfg.enabled: true`。

## 协议探测（JSON-RPC `http://127.0.0.1:18001/`）

| 调用 | HTTP | 结果 |
| --- | --- | --- |
| Public 方法 `test` | 200 | `this is test method, request is success`（`rpc-test.txt`） |
| `protenix` / `pxdesign` 合法 arguments | 500 | JSON-RPC `-32603` `internal service error`（模板把非业务错误映射为通用内部错误，响应里不回传底层文案） |
| `name: "/v1/protenix"` | 200 | `error_code` 10001 `method not found` |

底层明确错误由同进程的 `APIExecuter` 实测得到：`storage_mysql is not enabled`。服务日志只记录 `API method=[protenix]` 等，不打印该底层文案。这是模板契约，本切片未改受理或 Adapter。

## 边界

- 存储默认只开 SQLite；Auth/User 走主库 SQLite。Async/Task 固定走 `storage.MysqlDB`，未启用 MySQL 时受理失败，不把 Task 改造成 SQLite，也不安装 MySQL。
- 功能入口尚未接线到原生 CLI，不跑 GPU。
- 取消：本切片无生产级取消。若后续接线长任务，必须跟踪实际上游进程或进程组。
- `protenix_service/example_files/config_local.yaml`、`protenix_service/data/`、服务二进制已写入忽略规则，`git status` 不会把它们列为待提交文件。
