# 设计说明

面向维护者的实现口径（使用者请看仓库根 `README.md`）。

## 运行栈

- Protenix 与 pxdesign 封装各自独立，CLI 当前只在 bioBox 所在机器执行。`cli_cfg` 中两项 `host` 均须留空。`bb_cli_proc.Run` 在启动命令前拒绝非空的 `Spec.Host`，不会调用 SSH。当前未实现跨机文件传输和远程进程管理。本机没有 CUDA 不影响封装。CUDA 13 与 Python 3.14 是本机执行计算的安装条件，Node 24 LTS 在编排侧。
- torch：仅从 `https://download.pytorch.org/whl/cu130` 安装 cp314 轮子（当前验证 2.14.1+cu130）
- 不用 Docker / conda / micromamba；不用 Python 3.11 回退

## 源码与约束

- `build_srcs/protenix` 引用 [bytedance/Protenix](https://github.com/bytedance/Protenix)，`build_srcs/pxdesign` 引用 [bytedance/PXDesign](https://github.com/bytedance/PXDesign)。主仓以两个 gitlink 锁定构建提交。Linux `pack` 要求子模块已检出且 HEAD 与 gitlink 一致，再用 `git archive` 导出快照，在 `src/SRC_SHA` 记录来源。
- `products[].source_ref` 只供 [显式更新上游](../dev/build.md#上游版本选择) 选择目标。默认 `latest` 指远端默认分支 HEAD。构建不自动解析这个值，更新子模块也不改 PXDesign 自身的依赖。
- 上游 `requirements.txt` 中有不兼容的版本时，在 `bb_suites/<suite>/deps.txt` 声明覆盖及理由。仅在生成[套件依赖清单](../dev/build.md#套件依赖清单)时解析覆盖，安装使用目标架构已锁定的结果。
- 运行期兼容补丁（如 argparse `%`、pxdbench json float32）只打在 prefix 内快照或 site-packages，不回写 submodule

## 双 prefix

- `bb_prefix/protenix` 与 `bb_prefix/pxdesign` 两套独立 venv，禁止合并
- pxdesign 链依赖官方钉死的 Protenix@v0.5.0+pxd（独立于 `build_srcs/protenix` 的检出版本）

## 交付物

**构建与部署的约定**　2026-12-16 16:55（北京时间），bioBox 构建讨论中用户要求「build.sh all build.sh 默认是同理啊」「默认构建是构建  准备运行环境是准备运行环境 不能混在一块」。

**示例交付约定**　2026-12-16 北京时间，bioBox 构建讨论中用户于 15:59 要求「打包的时候 放在程序里面 example_datas 目录」，16:01 补充「存下索引 列表不就行了？ 针对哪个版本 动态拼接索引」。

**当前实现**　为兼容仓库内已有调用，主仓保留 `example_test/` 下的自有材料和 `scripts/repo_src_defaults.sh` 头部的来源清单，不维护上游示例镜像。本机主程序包和 Linux 整合包按锁定版本生成 [`example_datas/INDEX.md` 和 `files/`](../dev/build.md#包内示例)。本机未检出源码时仍保留自有材料，并在索引中标明。已发布的 `v0.0.14` 不含这项调整。

**当前实现**　根目录 `build.sh` 负责编译和打包，不执行运行环境检查或安装。`./build.sh`、`./build.sh all` 和 `./build.sh release` 都构建本机 release。`all [mode]` 等同 `[mode]`，旧 `all` 用法只有显式指定平台目标才进入 `pack`。

- 本机主程序、SDK server、SDK client 及各自的 ZIP 位于 `build/local/<mode>/`。本机 ZIP 不含 Linux 安装脚本、systemd 单元、`runtime/` 或宿主检测脚本。
- Linux `pack` 将整合包、两份 SDK 包和两个独立单产品包写入 `build/upload_tmp_dir/`。公开 Release 只上传 `bioBox_*.zip`，详见 [发版工作流](../dev/build.md#发版工作流)。
- 整合包 `bioBox_linux_<arch>_<mode>_<version>.zip` 含服务二进制、`install_bioBox.sh`、用户级 systemd 单元、`check_host_env.sh`、`prepare_runtime_tools.sh`、`example_datas/`、`BUILD_INFO.txt` 和更新清单及说明。包内不带 `conf/config.yaml`，已有配置保留，缺失时由程序生成。
- `runtime/<app>/` 与对应单产品包共用安装材料。`install_<app>.sh` 是对外入口，`scripts/` 下有 `install_common.sh`、`prepare_runtime_<app>.sh`、`check_host_env.sh` 和 `prepare_runtime_tools.sh`。其余材料包括命令入口 `bin/<app>-run`、配置模板 `conf/<app>.env`、`git archive` 上游快照（`src/<app>/` + `src/SRC_SHA`）、`deps/`、`patches/`、`README.md` 和 `BUILD_INFO.txt`。
- 套件顶层 `examples/` 沿用原有读取位置。若同一份锁定快照含 `src/<app>/examples/`，打包时将其移到顶层，只保留一份。

仓库开发环境由根目录 `prepare_runtime.sh` 显式选择 `protenix`、`pxdesign` 或 `all`，通过 `scripts/repo_src_defaults.sh` 定位 submodule。该仓库路径配置不随包交付。`scripts/check_host_env.sh` 默认或传 `check` 只读检查并输出脱敏结果，拒绝旧参数 `install`。系统项缺失时阻止所有安装。系统项满足后，用户工具由显式准备或交付安装流程处理。

## 安装布局

2026-12-23，bioBox 原会话 `f9e6b552-65de-4bf5-a7f6-1f5bc4afa69a`，断点 `5f1f24e8`。用户要求「成套独立啊要。不管用户还是啥 要么彻底隔离」。安装目录决定操作哪套程序和运行环境，系统用户决定由谁管理。服务归属不明时拒绝操作。并行部署需要为每套实例单独配置端口和数据路径，详见[安装](../dev/install.md#安装)。

- 独立模式（单产品包 `install_<app>.sh`）：安装目录默认 `~/.local/share/<app>`（`<APP>_PREFIX` 覆盖），不需要 sudo
- 整合包由运行服务的普通用户通过 `install_bioBox.sh` 安装。安装前缀默认为 `$INSTALL_HOME/.bioBox`，可用 `BIOBOX_PREFIX` 覆盖。安装脚本调用包内 `runtime/<app>/install_<app>.sh` 并显式传入 `<APP>_PREFIX`，运行时位于 `<安装前缀>/runtime/<app>/`，uv 托管的 Python 与缓存位于 `<安装前缀>/runtime/uv/`。用户身份与权限见 [安装规则](../dev/install.md#前缀与身份)。
- Python 环境和权重不打进 ZIP。安装时用 uv/pip 现场建 venv，通过环境自检后保留。服务启动时按套件检查资源，缺件只限制相关功能。成员可查询 [resource.availability](ability_resource.md)，入队和执行前分别复查。资源准备权限和下载策略仍由管理员控制。`WEIGHTS_REUSE_FROM` 已退役。
- `releases/<版本>/` 每版一套 venv。`update` 自检通过后切换 `current`，将切换前的版本记为 `previous`。`rollback` 成功后用掉 `previous`，再次调用保持当前版本。整合包回退失败时按本次快照恢复两条链接，全部恢复后才重启原本运行的服务。
- 2026-12-23，bioBox 原会话 `f9e6b552-65de-4bf5-a7f6-1f5bc4afa69a` 断点 `00b7b453`、任务 `5534f862`。用户要求「记住你的回退不会回跷跷板」，并确认「可以，先按 P0、P1 推进」。主程序默认只选升级备份，回退前创建的保护副本须显式选择。验收要检查目标版本、配置、服务状态及失败后的重试结果。见[运行时回退](../dev/install.md#失败恢复与脚本清理)和[主程序回退](../dev/online_update.md#回退目标与失败恢复)。
- `update` 保留 `conf/`（配置）和 `data/`（权重）。单个运行时的 `install_<app>.sh uninstall` 默认保留两者，加 `--purge` 才删除。`install_bioBox.sh` 菜单 3 整体卸载会删除整个安装前缀（含权重）。

## 验收分层

脚本可跑、zip 生成、`<app>-run ... --help`、GPU 真推理（有 CIF、无 ERR/、GPU util>0）是不同层级，不可互相替代。

<!-- acceptance rerun marker -->

## 套件扩展点与当前机制边界

- 当前业务层支持 `protenix`（默认 `v1`、`use_msa=false`，`cli_cfg.protenix.version_runtimes.v2.binary` 默认为空字符串，未配置时拒绝）与 `pxdesign`（固定 `PINNED_PROTENIX_REF=d18aa1daadd02a001b32bc7fa2278fc8a2f8f025`、`preview`、`use_msa=false`）。
- `bb_build/pre_build_config_template.yaml` 的 `products[]` 声明交付套件。`install_script` 指向 `bb_suites/<suite>/install_<suite>.sh`，`runtime_prepare_script` 指向 `scripts/suites/<suite>/prepare_runtime_<suite>.sh`。`scripts/linux_release_pack.sh` 归档这些脚本，并将套件顺序和资源集合写入整合包的 `BUILD_INFO.txt`。`example_files/install_bioBox.sh` 读取这份清单，套件安装脚本通过 `scripts/install_common.sh` 调用各自的准备脚本。交付依赖只约束打包顺序，业务调用关系由对应模块实现。
- 机制缺口：尚未建立动态多套件加载器或 `bb_suites/<suite>/<version>` 同名多版本目录轴，不宣称任意套件或同名多版本已开箱支持。
