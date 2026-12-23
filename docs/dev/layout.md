# 目录与包职责

短介绍见根目录 [README.md](../../README.md) 的目录树。装配、协议和存储的强制规则以 [AGENTS.md](../../AGENTS.md) 为准，本页不重复契约全文。

## 主仓工程树

在仓库内运行以下命令，按层级列出当前提交中的目录和文件。把 `HEAD` 换成标签或提交号就能查看对应版本，无需切换分支或检出子模块。

```sh
git ls-tree --full-tree -rt HEAD | awk -F '\t' '{
  depth = split($2, path, "/")
  suffix = $1 ~ / tree / ? "/" : ($1 ~ / commit / ? " [子模块]" : "")
  printf "%*s%s%s\n", (depth - 1) * 2, "", path[depth], suffix
}'
```

树中保留 bioBox 自己维护的接入代码、脚本和补丁。`build_srcs/` 只列出 `protenix` 和 `pxdesign` 两个挂载点。用 `git ls-tree --full-tree HEAD:build_srcs` 查看各自锁定的提交。清单不包含未提交的改动和本地构建产物。

## 服务入口

`main.go`、`resource_cmd.go`、`config_path.go` 是 Go 服务入口。`resource` 子命令在缺配置时于 `--root`（或 `BIOBOX_PREFIX`，否则可执行文件目录）下生成缺省 `conf/config.yaml`。debug 读当前工作目录下的示例配置，test/release 读 `setupApp` 选出的可执行文件目录中的配置。资源准备入口见 [计算套件](suites.md#资源准备入口)。详见 [调试手册](debug.md)。

## bb_ability

领域能力的唯一装配入口：父包显式加载直属子包，子包在 `LoadAPIMethods()` 里注册方法。新子包必须由直属父包加入加载调用。

- `bb_ability_protenix` / `bb_ability_pxdesign`：两个计算能力及其入参校验
- `bb_ability_adapter_protenix` / `bb_ability_adapter_pxdesign`：由父包显式 `Load()`，不注册 API 方法
- `bb_ability_flow`：组合方法按序调用基础方法的同一批函数；失败消息以出错的基础方法名开头；提交类组合先校验再入队，入队即返回 `task_id`
- `bb_ability_task` / `bb_ability_file` / `bb_ability_user` / `bb_ability_admin` / `bb_ability_resource`：任务、行业文件、用户、管理与资源准备

各域对外方法与流程见 [docs/bb_service](../bb_service/)。

## bb_api

协议适配和唯一业务执行入口。JSON-RPC、MCP、WebSocket、gRPC 只解析本协议外壳，交给 `bb_api_executer.APIExecuter`。`bb_api_supported_methods` 只承载共享方法结构，不引用 `bb_ability`。鉴权在 `bb_api/bb_api_auth`，不进 `bb_ability`。

完整目标契约见 [docs/bb_service/api_description.md](../bb_service/api_description.md)。

## 其它包

| 路径 | 职责 |
|---|---|
| `bb_cli_proc/` | 两个计算能力共用的命令/进程执行基础设施，不放进 `bb_ability` |
| `bb_common/bb_app_path` | 在不改 cwd 和环境变量的前提下解析本服务拥有的路径 |
| `bb_common/bb_resource` | 在消费方启动前准备并校验资源文件 |
| `bb_common/bb_structure_cartoon` | 业务 Web 和调试台共用的结构绘图源码。两端用 `file:` 引用本地包 `@biobox/structure-cartoon`，各自提供 Three.js 并维护自己的 `structure_stage.ts` |
| `bb_config/` | 服务配置与缺省资源清单 |
| `bb_custom_cmd/` | `version`、`update`、`rollback` 入口，负责程序和配置的替换与恢复 |
| `bb_custom_cmd/bb_user_unit/` | 用户单元归属、目标程序兼容性、模板渲染和重启核验。父包传入执行 `systemctl --user` 的 Go 回调 |
| `bb_docs/` | 只 embed `gen_api_docs.sh` 生成的 `api_methods.md`，内部契约不进包 |
| `bb_frontend/` | 业务 Web 从 `src/index.ts` 启动，管理页仅 admin 可见 |
| `bb_policy/` | 策略与周期维护调度 |
| `bb_runtime_resource/` | 已安装运行时资源的契约 |
| `bb_storage/` | 唯一存储入口，业务经 `GormDB` / `GormAutoMigrate` |
| `bb_test_ui/` | 多协议调试台入口在 `web/src/index.ts`，任务流页面在 `flow_debug.html`。`GET /docs_api` 是对外文档的唯一渲染页 |
| `bb_binarys/` | SDK server/client 的 C 归档入口，构建规则见 [build.md](build.md#sdk) |
| `bb_build/` | 预构建模板、两份 Linux 架构配置、配置校验与构建共用函数，见 [交付归属与扩展](build.md#交付归属与扩展) 和 [脚本与生成器](build.md#脚本与生成器) |
| `bb_suites/` | 主仓维护的套件启动脚本、依赖清单、安装脚本和 PXDesign 补丁，见 [计算套件](suites.md) |
| `build_srcs/` | `protenix`、`pxdesign` 子模块，构建版本由主仓 gitlink 锁定 |
| `scripts/` | 根目录 `build.sh` 调用这里的[打包脚本](build.md#脚本与生成器)，`prepare_runtime.sh` 单独调用[开发环境准备脚本](build.md#开发环境准备) |
| `example_files/` | Linux 整合包从这里收集安装脚本和服务单元。`config_example.yaml` 仅供参考，不随包分发。详见 [安装规则](install.md) |
| `example_test/` | 主仓维护 [README.md](../../example_test/README.md)、`bbcall.sh` 和 `params/`。仅打包时改用 [`example_datas/`](build.md#包内示例) |
