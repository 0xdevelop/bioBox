# 计算套件

Protenix 与 PXDesign 的依赖、包装入口和安装脚本在 `bb_suites/`。它们不是 Go 领域包。上游源码在 `build_srcs/` 的 git submodule 里，不修改内部源码。单包说明与资源准备见 [docs/bb_upstream](../bb_upstream/)。整合包与独立包的安装步骤见 [安装规则](install.md)。

## 两套环境不可合并

`protenix` 用最新上游；`pxdesign` 链依赖官方钉死的 Protenix v0.5.0+pxd。两者始终是独立 venv。独立模式各自安装；同机整合安装放在安装前缀的 `runtime/` 下（默认 `$HOME/.bioBox/runtime/`）。这不是两条命令必须在同一台机器上的配置约束。

## 包装入口

- `bb_suites/protenix/protenix-run`：加载 `conf/protenix.env` 和当前版本的 venv，再执行上游 `protenix`。`pred` 未给 `-n` 时用配置里的 `PROTENIX_MODEL`。上游 `pred` 在样本出错时仍可能返回 0、只写 `<out_dir>/ERR/`；包装入口检测到 `ERR/` 就返回 3。
- `bb_suites/pxdesign/pxdesign-run`：同样加载对应 env 与 venv 再执行上游入口。

## 安装脚本

- 独立单产品：在发布包解压目录执行 `install_protenix.sh` / `install_pxdesign.sh`（`install|update|rollback|uninstall [--purge]|status`）。默认前缀分别是 `~/.local/share/protenix` 与 `~/.local/share/pxdesign`，可用 `PROTENIX_PREFIX` / `PXDESIGN_PREFIX` 覆盖，不需要 sudo。
- 整合安装的前缀脚本在 `scripts/suites/`，由整合包安装流程调用，把套件放进 `BIOBOX_PREFIX/runtime/`。
