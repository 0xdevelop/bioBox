# bioBox

把 [Protenix](https://github.com/bytedance/Protenix)（结构预测）和 [PXDesign](https://github.com/bytedance/PXDesign)（蛋白设计）打成可在 NVIDIA GPU 机器上原生安装的命令行工具，并整合为对外提供队列与多协议接口的 Go 服务 `bioBox`（Go module：`github.com/0xdevelop/bioBox`；gRPC wire package 兼容保持 `protenix_service.api.v1`；JWT 默认 `issuer`/`audience` 兼容保持 `protenix_service`；API key 前缀：`ptxk_`）。不用 Docker、conda。

程序级 runtime（选配置、监听、调度、容错）承载挂上去的业务。bioBox 在这层上面挂 Protenix（v1 / v2）和 pxdesign，两条各自先做前置检查，符合才调用。test_ui 是多协议 API 调试台；`bb_frontend` 是带登录的业务 Web（登录后业务页为 `/` 或 `/business`，管理页为 `/manage`，仅 admin 可见入口）。图：[docs/biobox_runtime.html](docs/biobox_runtime.html)。同关系说明：[docs/biobox_runtime.md](docs/biobox_runtime.md)。

## 使用与安装

两种用法互不干扰：

- **独立使用**：单产品包，解压后执行 `install_<app>.sh`，默认装到 `~/.local/share/<app>`（`<APP>_PREFIX` 可改），不需要 sudo。单包说明见 [docs/bb_upstream](docs/bb_upstream/)。
- **与 Go 服务一起安装**：到 [GitHub Release](https://github.com/0xdevelop/bioBox/releases) 取当前正式版的 API 整合包，用即将运行服务的普通用户执行 `install_bioBox.sh`。默认装到 `$INSTALL_HOME/.bioBox`（通常是该用户家目录下的 `.bioBox`，可用 `BIOBOX_PREFIX` 覆盖）。开机未登录自启需要一次明确授权：`sudo loginctl enable-linger <用户>`。不要用纯 root 登录安装。`WEIGHTS_REUSE_FROM` 已退役。

安装步骤、菜单、目录与权限约束见 [安装规则](docs/dev/install.md)。手动升级用 `bioBox update` / `rollback`，读安装前缀 `conf/config.yaml` 的 `update` 段，不自动升级，说明见 [在线升级](docs/dev/online_update.md)。

## 开发手册

构建、打包、发版入口、目录约定和套件边界，统一从 [docs/dev](docs/dev/README.md) 进入。

## 调试手册

debug / test / release 读哪份配置、默认端口、test_ui，以及 GoLand 的 `bioBox-debug`（调本地 Go）与 `bioBox-remote-debug`（断点在 Mac 的 GoLand，进程在 Spark），见 [调试手册](docs/dev/debug.md)。不要用 release 二进制假装打开调试模式。

## 仓库目录结构

每一项只写短介绍。需要展开的开发细节见 [`docs/dev`](docs/dev/README.md)。`docs/bb_service`、`docs/bb_build`、`docs/bb_upstream` 仍是成品文档，不搬家。

- `main.go` / `resource_cmd.go` / `config_path.go` — 服务入口与 resource 子命令；[详情](docs/dev/layout.md#服务入口)
- `bb_ability/` — 领域能力注册与装配；[详情](docs/dev/layout.md#bb_ability)
- `bb_api/` — 协议适配与唯一执行入口；[详情](docs/dev/layout.md#bb_api)
- `bb_cli_proc/` — 计算能力共用的进程执行基础设施；[详情](docs/dev/layout.md#其它包)
- `bb_common/` — 路径解析与资源准备等通用件；[详情](docs/dev/layout.md#其它包)
- `bb_config/` — 服务配置
- `bb_custom_cmd/` — 自定义命令
- `bb_docs/` — 对外 API 文档的 embed
- `bb_frontend/` — 带登录的业务 Web
- `bb_policy/` — 策略与周期维护调度
- `bb_runtime_resource/` — 已安装运行时资源契约
- `bb_storage/` — 唯一存储入口
- `bb_test_ui/` — 多协议 API 调试台
- `bb_binarys/` — SDK server/client 的 C 归档；[详情](docs/dev/build.md#sdk)
- `bb_build/` — 预构建配置模板与双架构固化清单；[详情](docs/dev/build.md)
- `bb_suites/` — Protenix / PXDesign 包装、依赖与安装脚本；[详情](docs/dev/suites.md)
- `build_srcs/` — 上游源码 submodule，不改内部源码
- `build.sh` / `git_tag.sh` / `gen_*.sh` — 构建、发版与生成入口；[详情](docs/dev/build.md)
- `scripts/` — Linux 打包、前缀安装与检查；[详情](docs/dev/build.md#脚本与生成器)
- `example_files/` — 安装脚本与配置示例；[安装规则](docs/dev/install.md)
- `example_test/` — 正式测试资产；[用法](example_test/README.md)
- `docs/`
  - `bb_service/` — 服务与 API 成品文档
  - `bb_build/` — 构建、发版与验收记录
  - `bb_upstream/` — 上游资源与单包说明
  - `dev/` — 开发手册与调试手册；[开发手册](docs/dev/README.md)、[调试手册](docs/dev/debug.md)
- `AGENTS.md` / `CLAUDE.md` — 项目契约
- `changelog/` — 已发布版本说明

## 交付物与现行发版

当前正式版是 [v0.0.12](https://github.com/0xdevelop/bioBox/releases/tag/v0.0.12)。公开 Release 附件是 **12 个** `bioBox_*.zip`：API 整合包、SDK server、SDK client，各有 release / test，再乘 linux amd64 / arm64。没有总 `SHA256SUMS`。打包过程仍会生成独立的 `protenix_*` / `pxdesign_*` zip，但不作为公开 Release 附件。

发版由无参 `./git_tag.sh` 触发。`.github/workflows/release.yml` 在 `ubuntu-24.04`（amd64）与 `ubuntu-24.04-arm`（arm64）上并跑：每台机执行 `FORCE_PACK=1 bash ./build.sh pack release linux_<arch>`，再 `pack test linux_<arch>`。步骤名 `Upload to Assets` 只上传 `./build/upload_tmp_dir/bioBox_*.zip`，不会把 `upload_tmp_dir/*` 全传上（避免带上独立套件 zip，也避免同名校验文件冲突）。不经 Actions artifacts 中转，也不再回拉后二次上传总 `SHA256SUMS`。

本机入口仍是 `bash ./build.sh` 与 `bash ./build.sh test`；正式发版在原生分 arch 的 runner 上用上述 `pack` 等价命令。构建与上传细节见 [构建、打包与发版](docs/dev/build.md)。历史验收记录留在 [docs/bb_build](docs/bb_build/)，不当作现行发版说明。

## 其它说明

- 系统设计、API 与各域能力：[docs/bb_service](docs/bb_service/)
- 任务查询与只读步进：[任务操作说明](docs/bb_service/task_operations.md)
- 验证码日志与可选邮件：[操作说明](docs/bb_service/verification_delivery.md)
- 上游资源准备：[资源准备契约](docs/bb_upstream/resource_preparation_contract.md)
