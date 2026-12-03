# 项目协作约定

完整项目契约以 `AGENTS.md` 为准。

## 新会话对齐（本文件是唯一自动加载入口，其余文档必须显式读）

动手前按改动域先读完对应文档，再动代码：

- 任何改动：`AGENTS.md`（全量强制规则）。
- API 编排 / 协议 Adapter / 执行链 / 新增方法：`docs/bb_service/api_description.md`。
- 架构总览与模版使用方式：`README.md`。
- 安装、构建与本地调试：`docs/dev/install.md`、`docs/dev/build.md`、`docs/dev/debug.md`。

## 会话必守硬边界（摘要，全文以 `AGENTS.md` 为准）

- JSON-RPC、MCP、WebSocket、gRPC 只是通信协议 Adapter，统一运输 `tools/call → name → arguments`，统一返回 MCP `CallToolResult`；不得各自分叉业务调用格式。
- `bb_api_executer.APIExecuter` 是唯一业务执行入口；禁止第二套业务 `switch`、`Invocation`、Method Handler 中间层、返回分发器、跨协议广播。
- 新增业务方法只增加对应 Ability 子包内注册和直属父包（`bb_ability`）加载调用，不修改 Adapter、`APIExecuter` 或 proto；装配按“父包带子包”，禁止隐藏 `init()`、反向注册、反射扫描。
- `.proto` 源只放 `bb_api/bb_api_grpc/proto`，生成的 `.pb.go` 只放 `bb_api/bb_api_grpc/bb_protobuf`，只由根目录 `gen_proto.sh` 生成。
- `bb_storage` 包是唯一存储入口。`storage_cfg` 里 `enabled: true` 的引擎都会打开，可以同时使用。业务经 `bb_storage.GormDB(ctx)`，表结构以 Go model + `bb_storage.GormAutoMigrate` 为事实源。
- 2026-11-03 本会话用户追加：程序固定存储以 `storage_cfg.primary` 指定唯一主关系库，多关系库时必填，`GormDB(ctx)` 返回主库。用户明确「storage 是程序本身用的」；Ability 动态处理外部数据源直接用 SDK `New` 创建并关闭独立实例，与程序全局实例并存，详见 `AGENTS.md` 存储补充。
- **禁止自造流程与工具程序**：不建独立小工具 main 包 / 测试程序包，工具代码不进服务二进制、不塞进既有功能包；生成类工具：与模板相同的 `gen_frontend.sh`、`gen_proto.sh`、`gen_test_ui.sh`、`gen_api_docs.sh` 在仓库根，`scripts/` 只留本仓的 `gen_pre_build_config.sh` 和 `gen_release_assets.go`，配套 `//go:build ignore` 单文件（`tools.go` 同款隔离）。不堆无验收价值的 `*_test.go`。动任何既有包前先确认其定位。
- Auth 是 API 准入域，实现位于 `bb_api/bb_api_auth`；APIExecuter 统一准入门禁在 Execute 前验 `arguments.jwt_token` 并即时将其从 arguments 移除，业务方法经 `bb_api_auth_session.AuthenticatedUser(ctx)` 取身份、不自行鉴权、不见 token；`jwt_token` schema 由方法注册表按非 Public 自动注入，业务注册禁止声明。
- API 文档链：`bb_docs/api_methods.md` 由根目录 `gen_api_docs.sh` 从方法注册表生成（功能域编号分组，正文不带 TOC；域树形分类目录在 `/docs_api` 渲染页左侧，实现在 `web/src/docs_api.ts`），禁止手改。对外只有 `GET /docs_api` 单渲染页（内容由 `bb_test_ui` 服务端注入，页面源码 `bb_test_ui/web/src/docs_api.*`，无原始文件路由）；`api_description.md` 等内部契约不对外、不 embed。

## 本地运行事实

- 默认端口从 `17168` 起：JSON-RPC `17168`、MCP `17169`、test_ui `17170`、WebSocket `17171`、gRPC `17172`、frontend `17173`。生成缺省只绑 `127.0.0.1`。`example_files/config_example.yaml` 里的 `13001` 起端口只是示例，不是代码缺省，也不会被安装拷贝。
- 本地调试用 `go run .` 或 GoLand 的 `bioBox-debug` / `bioBox-remote-debug`。模式由编译时的 `mRunMode` 决定。debug（`go run .` 默认也是 debug）读当前工作目录下的 `example_files/config_local.yaml`（不存在则按缺省生成，该文件已被 gitignore）；test/release 读可执行文件目录中的 `conf/config.yaml`。不要用 release 二进制假装打开调试模式。详见 [docs/dev/debug.md](docs/dev/debug.md)。改码重测前按端口精确结束旧进程再重启。
- 会话临时文件一律放项目根 `tmp/`（允许整体删除，不得承载续做状态）。

## 代码注释

不要写文件首行或文件头注释（包括 package 块头叙事）。开发详情写在 `docs/dev`，调试说明写在 `docs/dev/debug.md`，并与根目录 README 的短介绍联动。
函数注释只在有必要时保留，只写该函数干什么、怎么用，不写业务解释、背景或架构演绎。清晰函数不要补课式加注释。
