# 计算套件

Protenix 与 PXDesign 的依赖、包装入口和安装脚本在 `bb_suites/`。它们不是 Go 领域包。上游源码在 `build_srcs/` 的 git submodule 里，不修改内部源码。单包说明与资源准备见 [docs/bb_upstream](../bb_upstream/)。整合包与独立包的安装步骤见 [安装规则](install.md)。

## 两套环境不可合并

`protenix` 按主仓 gitlink 固定的 `bytedance/Protenix` 提交打包，版本选择见[上游版本选择](build.md#上游版本选择)。`pxdesign` 链依赖官方钉死的 Protenix v0.5.0+pxd。两者始终是独立 venv。独立模式各自安装；同机整合安装放在安装前缀的 `runtime/` 下（默认 `$INSTALL_HOME/.bioBox/runtime/`）。这不是两条命令必须在同一台机器上的配置约束。

## 包装入口

- `bb_suites/protenix/protenix-run`：加载 `conf/protenix.env` 和当前版本的 venv，再执行上游 `protenix`。`pred` 未给 `-n` 时用配置里的 `PROTENIX_MODEL`。上游 `pred` 在样本出错时仍可能返回 0、只写 `<out_dir>/ERR/`；包装入口检测到 `ERR/` 就返回 3。
- `bb_suites/pxdesign/pxdesign-run`：同样加载对应 env 与 venv 再执行上游入口。

## 安装脚本

- 根目录 `prepare_runtime.sh` 要求显式选择 `protenix`、`pxdesign` 或 `all`，只准备开发环境，不下载模型资源。两套环境默认分别位于 `bb_prefix/protenix/` 和 `bb_prefix/pxdesign/`。`build.sh` 的任何构建模式都不准备套件环境。
- Linux 单产品包保留 `install_protenix.sh` / `install_pxdesign.sh`（`install|update|rollback|uninstall [--purge]|status`）。默认前缀分别是 `~/.local/share/protenix` 与 `~/.local/share/pxdesign`，可用 `PROTENIX_PREFIX` / `PXDESIGN_PREFIX` 覆盖，不需要 sudo。
- 整合包保留 `install_bioBox.sh`，通过 `runtime/<suite>/install_<suite>.sh` 管理安装前缀下的两套运行环境。
- 内部准备脚本在仓库中为 `scripts/suites/<suite>/prepare_runtime_<suite>.sh`，打包后位于各套件的 `scripts/` 目录。`check_host_env.sh` 只做宿主检查，`prepare_runtime_tools.sh` 在系统项满足后按需准备用户工具。详见 [安装规则](install.md#宿主检查与安装)。

## 资源准备入口

资源准备是同一套 `bb_resource` / `bb_runtime_resource` 环节，既可独立调用，也可被安装脚本或运行中的服务组合调用。不要靠“当前正好是解压包里的 bioBox 二进制目录”去猜根。

独立或组合调用同一入口：

```bash
bioBox resource --root <产品前缀> --env-file <已替换 @PREFIX@ 的 runtime env> status protenix.v1
bioBox resource --root <产品前缀> --env-file <env> prepare protenix.v1 --confirm <status 返回的 token>
```

- `--root`（或 `BIOBOX_PREFIX`）：产品/安装前缀。`conf/config.yaml` 和 `data/resource_state/` 写在这里，不写到解压包目录。缺省仍是可执行文件目录（已安装的 `~/.bioBox/bioBox` 正好就是前缀）。
- `--env-file`（或 `PROTENIX_ENV_FILE` / `PXDESIGN_ENV_FILE`）：已经替换过 `@PREFIX@` 的 runtime env。不传时，只要 `<root>/runtime/<app>/conf/<app>.env` 存在就读它（由 `--root` 决定，不跟协调器二进制目录走）。若读到仍含 `@PREFIX@` 的模板，状态是 `misconfigured`，不会再收成 `unsupported`。
- `status` 是只读 check；`prepare` 在文件已就绪时直接成功，失败后可原样重跑。默认关闭自动下载：缺文件时状态是 `download_disabled`，会列出应放置的 pin 路径，以及如何打开下载并 `--confirm`。PXDesign 对称，集合 ID 为 `pxdesign.preview`。
- 安装脚本组合调用上述入口。资源未就绪（`download_disabled` / `misconfigured` / `awaiting_confirmation`）时，`prepare_runtime_<suite>.sh` 与独立 `install_<app>.sh` 以退出码 10 结束该版本的运行环境准备（不切换 `current`，已写配置保留），不把这一步当成可推理。整合包 `install_bioBox.sh` 收到退出码 10 后继续写入日常 API 服务（二进制与用户单元），并打印同一套接续命令；不要为此把默认下载打开。
