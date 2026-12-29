# bioBox

把 [Protenix](https://github.com/bytedance/Protenix)（结构预测）和 [PXDesign](https://github.com/bytedance/PXDesign)（蛋白设计）打成可在 NVIDIA GPU 机器上原生安装的命令行工具，并整合为对外提供队列与多协议接口的 Go 服务 `bioBox`（Go module：`github.com/0xdevelop/bioBox`；gRPC wire package 兼容保持 `protenix_service.api.v1`；JWT 默认 `issuer`/`audience` 兼容保持 `protenix_service`；API key 前缀：`ptxk_`）。不用 Docker、conda。

程序级 runtime（选配置、监听、调度、容错）承载挂上去的业务。bioBox 在这层上面挂 Protenix（v1 / v2）和 pxdesign，两条各自先做前置检查，符合才调用。test_ui 是多协议 API 调试台；`bb_frontend` 是带登录的业务 Web（登录后业务页为 `/` 或 `/business`，管理页为 `/manage`，仅 admin 可见入口）。图：[docs/biobox_runtime.html](docs/biobox_runtime.html)。同关系说明：[docs/biobox_runtime.md](docs/biobox_runtime.md)。

## 使用与安装

两种用法互不干扰：

- **独立单产品包**由 Linux `pack` 生成，不列入公开 Release。包内入口为 `install_<app>.sh`，默认目录为 `~/.local/share/<app>`（`<APP>_PREFIX` 可改）。独立模式仍有协调器依赖，使用限制见 [单包说明](docs/bb_upstream/)。
- **与 Go 服务一起安装**：到 [GitHub Release](https://github.com/0xdevelop/bioBox/releases) 取当前正式版的 API 整合包，用即将运行服务的普通用户执行 `install_bioBox.sh`。默认装到 `$INSTALL_HOME/.bioBox`（通常是该用户家目录下的 `.bioBox`，可用 `BIOBOX_PREFIX` 覆盖）。开机未登录自启需要一次明确授权：`sudo loginctl enable-linger <用户>`。不要用纯 root 登录安装。`WEIGHTS_REUSE_FROM` 已退役。

安装步骤、菜单和权限见[安装规则](docs/dev/install.md)。服务已启动但某个功能仍不可用时，可对照[安装结果说明](docs/dev/install.md#如何看安装结果)。用已下载的整合包更新时选菜单 2。主程序的 `bioBox update` 和 `bioBox rollback` 由用户手动执行，配置见[在线升级](docs/dev/online_update.md)。

## 开发手册

以下用法对应当前源码。使用旧版 ZIP 时请留意[安装脚本的清理范围](docs/dev/install.md#失败恢复与脚本清理)。

`./build.sh`、`./build.sh all` 和 `./build.sh release` 都构建本机 release。主程序和 SDK 位于 `build/local/<mode>/`。构建不检测或安装运行环境。Linux 交付包用 `./build.sh pack`。`./prepare_runtime.sh` 需显式选择套件，只准备开发环境，不下载模型资源。详见 [构建、打包与发版](docs/dev/build.md) 和 [开发手册](docs/dev/README.md)。

## 调试手册

debug / test / release 读哪份配置、默认端口、test_ui，以及 GoLand 的 `bioBox-debug`（调本地 Go）与 `bioBox-remote-debug`（断点在 Mac 的 GoLand，进程在 Spark），见 [调试手册](docs/dev/debug.md)。不要用 release 二进制假装打开调试模式。

## 仓库目录结构

每一项只写短介绍。需要展开的开发细节见 [`docs/dev`](docs/dev/README.md)。`docs/bb_service`、`docs/bb_build`、`docs/bb_upstream` 仍是成品文档，不搬家。

- `main.go` / `resource_cmd.go` / `config_path.go` — 服务入口与 resource 子命令；[详情](docs/dev/layout.md#服务入口)
- `bb_ability/` — 领域能力注册与装配；[详情](docs/dev/layout.md#bb_ability)
- `bb_api/` — 协议适配与唯一执行入口；[详情](docs/dev/layout.md#bb_api)
- `bb_cli_proc/` — 计算能力共用的进程执行基础设施；[详情](docs/dev/layout.md#其它包)
- `bb_common/` — 路径解析、资源管理与两套 Web 共用的绘图源码 [详情](docs/dev/layout.md#其它包)
- `bb_config/` — 服务配置
- `bb_custom_cmd/` — 自定义命令
- `bb_docs/` — [全部 API 方法、默认准入与参数示例](bb_docs/api_methods.md)
- `bb_frontend/` — 带登录的业务 Web
- `bb_policy/` — 策略与周期维护调度
- `bb_runtime_resource/` — 已安装运行时资源契约
- `bb_storage/` — 唯一存储入口
- `bb_test_ui/` — 多协议 API 调试台
- `bb_binarys/` — SDK server/client 的 C 归档；[详情](docs/dev/build.md#sdk)
- `bb_build/` — 交付清单、配置校验和构建共用函数，[详情](docs/dev/build.md#脚本与生成器)
- `bb_suites/` — Protenix / PXDesign 包装、依赖与安装脚本；[详情](docs/dev/suites.md)
- `build_srcs/` — 主仓用 gitlink 锁定的上游子模块，[版本选择](docs/dev/build.md#上游版本选择)
- `build.sh` / `git_tag.sh` / `gen_*.sh` — 构建、发版与生成入口；[详情](docs/dev/build.md)
- `prepare_runtime.sh` — 开发环境准备入口，[用法](docs/dev/build.md#开发环境准备)
- `scripts/` — Linux 打包、套件环境准备与检查，[详情](docs/dev/build.md#脚本与生成器)
- `example_files/` — 安装脚本与配置示例；[安装规则](docs/dev/install.md)
- `example_test/` — [curl 示例、登录与只读核验](example_test/README.md#从调用到验收)，随包放在 [`example_datas/`](docs/dev/build.md#包内示例)
- `docs/`
  - `bb_service/` — 服务与 API 成品文档
  - `bb_build/` — 构建、发版与验收记录
  - `bb_upstream/` — 上游资源与单包说明
  - `dev/` — 开发手册与调试手册；[开发手册](docs/dev/README.md)、[调试手册](docs/dev/debug.md)
- `AGENTS.md` / `CLAUDE.md` — 项目契约
- `changelog/` — 已发布版本说明

## 交付物与现行发版

当前正式版是 [v0.0.25](https://github.com/0xdevelop/bioBox/releases/tag/v0.0.25)。公开 Release 附件是 **12 个** `bioBox_*.zip`：API 整合包、SDK server、SDK client，各有 release / test，再乘 linux amd64 / arm64。没有总 `SHA256SUMS`。打包过程仍会生成独立的 `protenix_*` / `pxdesign_*` zip，但不作为公开 Release 附件。

发版由无参 `./git_tag.sh` 触发。[Release 工作流](.github/workflows/release.yml) 的两台原生 runner 各自依次执行 `pack release` 和 `pack test`，核对本架构的全部待上传 ZIP，检查两个整合包并逐个独立链接 C SDK。通过后每台一次上传 `./build/upload_tmp_dir/bioBox_*.zip`。详见 [发版工作流](docs/dev/build.md#发版工作流)。[历史验收记录](docs/bb_build/) 只对应当时的版本。

## 其它说明

- 系统设计、API 与各域能力：[docs/bb_service](docs/bb_service/)
- 任务查询与只读步进：[任务操作说明](docs/bb_service/task_operations.md)
- [套件可用性与资源权限](docs/bb_service/ability_resource.md)
- 验证码日志与可选邮件：[操作说明](docs/bb_service/verification_delivery.md)
- 上游资源准备：[资源准备契约](docs/bb_upstream/resource_preparation_contract.md)
