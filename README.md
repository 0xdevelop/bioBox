# bioBox

把 [Protenix](https://github.com/bytedance/Protenix)（结构预测）和 [PXDesign](https://github.com/bytedance/PXDesign)（蛋白设计）打成可在 NVIDIA GPU 机器上原生安装的命令行工具，并整合为对外提供队列与多协议接口的 Go 服务 `bioBox`（Go module：`github.com/0xdevelop/bioBox`；gRPC wire package 兼容保持 `protenix_service.api.v1`；JWT 默认 `issuer`/`audience` 兼容保持 `protenix_service`；API key 前缀：`ptxk_`）。不用 Docker、conda。

两种用法互不干扰：

- **独立使用**：单产品包，`install_<app>.sh` 装到 `~/.local/share/<app>`（`<APP>_PREFIX` 可改），不需要 sudo。
- **与 Go 服务一起安装**：整合包由普通用户跑 `install_bioBox.sh`（沿用 Go 模板的 install / update / uninstall 菜单），默认装到该用户家目录下的 `.bioBox`（可用 `BIOBOX_PREFIX` 覆盖），不再用 `~/.local/share/bioBox`。运行时目录由脚本显式传入。Python/uv/venv 不以 root 运行。开机未登录自启需要一次明确授权 `sudo loginctl enable-linger <用户>`；授权一次即可，之后机器断电再开机也能自启。未授权时这不是用户级单元的默认能力。

## 运行流程

这是承载关系说明，不是业务前端。程序级 runtime（选配置、监听、调度、容错）承载挂上去的业务。存储不单列成步骤。API 执行器不指向存储。

bioBox 在这层上面挂 Protenix（v1 / v2）和 pxdesign。两条各自先做同一套前置检查，参数和阈值不同，符合才调用。

test_ui 是多协议 API 调试台。`bb_frontend` 是带登录的业务 Web，通过 MCP 提交两种计算并查询任务状态。登录后业务页为 `/` 或 `/business`，管理页为 `/manage`（仅 admin 可见入口，无权限时入口隐藏）。内嵌页面使用当前主机和服务配置的 MCP 端口。

图：[docs/biobox_runtime.html](docs/biobox_runtime.html)。同关系说明：[docs/biobox_runtime.md](docs/biobox_runtime.md)。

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
  - `dev/` — 开发详情（与本目录树联动）；[索引](docs/dev/README.md)
- `AGENTS.md` / `CLAUDE.md` — 项目契约
- `changelog/` — 已发布版本说明

## 交付物

公开 Release 仅三个附件：双架构整合包 + 一份 `SHA256SUMS`（只覆盖两包）。独立包仍内部构建、测试和保留安装脚本，不再作为发布附件。详见[交付与资源配置](docs/bb_build/release_delivery.md)。

内部每个 arch 仍构建三个 zip：

- `protenix_linux_{amd64,arm64}_release_v*.zip`、`pxdesign_linux_{amd64,arm64}_release_v*.zip`：独立单产品包
- `bioBox_linux_{amd64,arm64}_release_v*.zip`：整合包（`runtime/<app>/` 与单产品包内容相同）

## 一、独立使用（单产品包）

解压后：

```text
install_<app>.sh        安装/升级/回退/卸载/状态
README.md               使用说明
bin/<app>-run           安装后复制到安装目录的命令入口
conf/<app>.env          运行配置模板
scripts/                安装脚本（install_prefix_*、install_common）
deps/ patches/          依赖版本覆盖与运行期补丁
src/<app>/ src/SRC_SHA  上游源码快照（不依赖本仓库）
examples/               示例输入
BUILD_INFO.txt          版本、提交、源码 sha
```

前置条件：NVIDIA 驱动 + CUDA 13 工具链（`nvidia-smi`、`nvcc`，默认 `CUDA_HOME=/usr/local/cuda-13.0`）；能解析 Python 3.14 的 [uv](https://docs.astral.sh/uv/getting-started/installation/)（不在 Ubuntu LTS apt 里）。系统级缺项只提示官方安装指令，脚本不会自动 `apt`。软件级缺项（uv / Python 3.14）可跑 `./check_host_env.sh install` 装到用户前缀。公网访问用于 pip 依赖和模型权重。

```bash
unzip protenix_linux_arm64_release_v*.zip && cd protenix
./install_protenix.sh install
# PXDesign 同理
unzip pxdesign_linux_arm64_release_v*.zip && cd pxdesign
./install_pxdesign.sh install
```

| 命令 | 行为 |
| --- | --- |
| `install` | 首次安装到 `$<APP>_PREFIX`（默认 `~/.local/share/<app>`） |
| `update` | 用当前包升级；新版本构建失败不影响原版本，配置和权重保留 |
| `rollback` | 回到上一版本 |
| `uninstall` / `uninstall --purge` | 卸载程序保留配置和权重 / 连同配置和权重一起删除 |
| `status` | 版本、提交、是否可运行 |

换安装目录：`PROTENIX_PREFIX=/dir`（或 `PXDESIGN_PREFIX=/dir`）。既有资源只改 `runtime/<app>/conf/<app>.env` 根 value 或使用既有目录软链接；不复制，不再支持 `WEIGHTS_REUSE_FROM`。独立单产品包内的包装器会检查相邻协调器 `${PREFIX}/../../bioBox`，缺失时以 **exit code 4** 明确拒绝（独立安装闭环尚未验收）；环境-only 构建不等于安装/推理已验收。见[交付与资源配置](docs/bb_build/release_delivery.md)。

安装后目录：`bin/<app>-run`、`conf/<app>.env`、`data/`（权重）、`releases/<版本>/`（每版一套 venv，`current`/`previous` 符号链接指向）。

```bash
~/.local/share/protenix/bin/protenix-run pred -i input.json -o out --use_msa false -s 101
~/.local/share/pxdesign/bin/pxdesign-run pipeline --preset preview -i task.yaml -o out --N_sample 2
```

成功条件：退出码 0、输出目录有 `.cif`、无 `ERR/`、GPU 有占用。详细步骤（切模型、FAQ）见各包内 `README.md`。

## 二、与 Go 服务一起安装（整合包）

解压后的整合包主要包含：

```
  bioBox                           服务二进制（前端已嵌入）
  bioBox.service                   用户级 systemd 单元模板（路径占位符 __APP_DIR__；无 User=root）
  install_bioBox.sh                安装 / 升级 / 卸载 / 运行时回退 / 状态（菜单）
  check_host_env.sh                宿主环境检测（可独立运行；install 菜单会先走同一段检查）
  example_test/                    正式测试资产与 bbcall.sh
  runtime/protenix|pxdesign        原生运行时材料
```

包内不含 `conf/config.yaml`。首次启动时若安装目录还没有该文件，由程序按缺省生成（端口从 17168 起，只绑 127.0.0.1；运行时路径相对安装前缀）。仓库里的 `example_files/config_example.yaml` 只是示例，不是安装拷贝源。已有配置在安装、重装和升级时一律保留；升级不会改 `config.yaml`。

### 前置条件

- 用即将运行服务的普通用户执行安装脚本。不要用纯 root 登录安装。不自动创建专用用户。
- NVIDIA 驱动与 CUDA 13 工具链（`nvidia-smi`、`nvcc`，默认 `CUDA_HOME=/usr/local/cuda-13.0`）。这些系统级依赖不能打进包：`./check_host_env.sh`（默认只检测）缺项时打印当前架构的官方 apt/LTS 指令并非 0 退出，不会自动 `apt`。linux_amd64 与 linux_arm64（GB10 / DGX Spark 用 NVIDIA sbsa 源）指令不同。
- uv 与 Python 3.14 不是“主机必须先装好”的硬前提。`./check_host_env.sh install`（安装菜单选项 1 开始时也会调用）若缺失，会按 [uv 官方安装方式](https://docs.astral.sh/uv/getting-started/installation/)装到用户前缀，并明确提示装什么、装到哪里；不用 root 装 uv，也不伪造 uv 的 apt 包。也可用 `UV=/path/to/uv` 指定已有二进制。
- 公网访问用于 uv/pip 创建 Python 环境。权重默认使用明确本地内容 pin 且下载关闭；可显式确认选择 14 项上游 URL 下载，PXDesign 仍需既有 AF2 或补齐整包可信 pin，见[交付与资源配置](docs/bb_build/release_delivery.md)

### 安装

```
# 解压后可先独立检测宿主环境（只检测，不安装）
./check_host_env.sh
# 以普通用户执行安装（不要 sudo，除非要同时安排开机未登录自启）
./install_bioBox.sh
```

默认前缀是该用户家目录下的 `.bioBox`（文档里写作 `$HOME/.bioBox`；脚本用 `getent` 解析家目录，不用 `$HOME` 当真源），可用 `BIOBOX_PREFIX` 覆盖。单元仍写到 `~/.config/systemd/user/bioBox.service`（不随应用目录改到 `.bioBox`），安装时把 `ExecStart` / `WorkingDirectory` 写成已解析的绝对路径，用 `systemctl --user` 管理，不写 `User=`。未授权 linger 时，用户级单元只在该用户登录后启动，会话结束会停止。

若要开机（包括断电再开机）未登录即可用，需要一次明确授权（脚本不会在没有授权时偷偷 sudo）：

```
sudo loginctl enable-linger "$USER"
```

授权一次即可，以后机器断电再开机也能自启，不必再授权。也可以在安装时用该普通用户执行 `sudo ./install_bioBox.sh`：脚本会取 `SUDO_USER` 作为属主，家目录、安装前缀、用户单元都落在该用户下，Python/uv 仍以该用户运行，并在这次授权下 `enable-linger`。sudo 只用于这次授权，不把文件写到 `/root`，也不把默认改成向 `/etc/systemd/system` 写系统单元。纯 root 且没有有效 `SUDO_USER` 会被拒绝。不要用 `User=root`。

| 菜单 | 作用 |
|------|------|
| 1 install | 安装或重装。先装/升级两个运行时（失败则不动二进制与配置，并恢复本次已改动的运行时）；再更新二进制和用户级单元，`systemctl --user enable` + `start`。不覆盖已有 `conf/config.yaml` 和 `runtime/<app>/conf/<app>.env`；没有配置文件时不拷贝，留给程序启动时生成。若这次有明确授权（sudo + SUDO_USER），才 `enable-linger`（一次即可，断电再开机也能自启）。 |
| 2 update | 换二进制并升级运行时，然后 `systemctl --user` 重启。不需要 root，不为升级去 sudo，也不改 lingering 或 `config.yaml`。失败则回退本次改动的二进制、单元和运行时。 |
| 3 uninstall | 卸程序、数据、用户单元，不需要 root。只有要撤掉开机自启时才再要一次明确授权（`sudo loginctl disable-linger <用户>`）。若卸载时未授权撤 linger，不会把「留下 linger、单元已删」说成开机自启已完全清除。 |
| 4 rollback | 运行时回退到 `previous` |
| 5 status | 查看安装前缀、用户单元、linger 状态和运行时 |

### 安装后的目录

以下路径均相对于安装前缀（默认 `$HOME/.bioBox`）：

| 路径 | 内容 |
|------|------|
| `bioBox` | 服务二进制；旧版本 `bioBox.bak_<时间戳>` |
| `conf/config.yaml` | 服务配置；由程序在缺失时生成，安装脚本不覆盖 |
| `data/` | SQLite（`bioBox.db`）、作业目录 `cli_jobs/<task_id>/` |
| `logs/` | 服务日志 |
| `example_test/` | 正式测试资产 |
| `runtime/protenix/` | `bin/protenix-run`、`conf/protenix.env`、`data/`（权重与 CCD）、`releases/<版本>/venv`、`current`、`previous` |
| `runtime/pxdesign/` | `bin/pxdesign-run`、`conf/pxdesign.env`、`data/`（权重、AF2/MPNN）、`releases/<版本>/venv`、`current`、`previous` |
| `runtime/uv/` | uv 托管的 Python 解释器（venv 依赖它）与 uv 缓存 |
| `~/.config/systemd/user/bioBox.service` | 用户级 systemd 单元 |

同机整合安装时，两条 `host` 留空，服务在本机 exec `<前缀>/runtime/<app>/bin/<app>-run`。分机时给那一条填 `host`（本机 ssh 的目标，如 `user@gpu-a`），`binary` 写那台机器上的路径；可以只填一条，或填两台不同机器。远程依赖本机 `ssh`。`protenix` 的 v2 需要授权权重，`cli_cfg.protenix.version_runtimes.v2.binary` 默认为空（未配置时直接拒绝，不回退 v1）。

## 本地构建与开发调试

`./build.sh` 默认按本机编译主包；`./build.sh pack`、`./build.sh protenix`、`./build.sh pxdesign` 分别进入 Linux 发行打包和两个前缀安装。

```bash
git clone git@github.com:0xdevelop/bioBox.git && cd bioBox
git submodule update --init --recursive
./build.sh --help
./build.sh                          # 本机 release
./build.sh test                     # 本机 test
./scripts/gen_pre_build_config.sh all
FORCE_PACK=1 ./build.sh pack        # 双 arch Linux 包 → build/upload_tmp_dir/
./build.sh pack release linux_arm64
```

- 无参数、`release`、`test`、`debug` 不打 Linux 双架构包，也不安装 CUDA 前缀。SQLite 沿用本机 CGO，脚本不把 `CGO_ENABLED` 设成 0，也不改 `GOOS`。
- `pack` / `all` / `protenix` / `pxdesign` 仍是 Linux 发行与 CUDA 13 前缀安装。Actions 调用 `bash ./build.sh pack release linux_<arch>`。在 macOS 上打 Linux 包会要求对应交叉编译器。
- 不经过 `build.sh` 时先跑 `./gen_test_ui.sh && ./gen_frontend.sh`（`dist/` 不进仓，缺产物时 `go build` 会失败），再 `go build -o bioBox .`。`bioBox.exe` 只在 Windows 上执行根 `./build.sh` 时生成，不是这条手工命令的产物。仓库不另加 Windows 脚本。
- 需要 Go（`go.mod` 指定版本）、bun（现场构建前端与 test_ui）、打 zip 时还要 zip。打非本机 Linux arch 时交叉编译器默认 `x86_64-linux-gnu-gcc` / `aarch64-linux-gnu-gcc`，可用 `CC_linux_amd64` / `CC_linux_arm64` 指定。
- debug 读 `example_files/config_local.yaml`；test 与 release 读可执行文件目录下的 `conf/config.yaml`。文件不存在时生成缺省配置。`example_files/config_example.yaml` 是示例，可复制成被 gitignore 的 `config_local.yaml`。默认端口：JSON-RPC `17168`、MCP `17169`、test_ui `17170`、WebSocket `17171`、gRPC `17172`、frontend `17173`。`example_files/config_example.yaml` 里若仍出现 `13001` 起的端口，只是示例，不会被安装拷贝，也不是代码生成的缺省值。
- Mac 上选 `bioBox-debug` 调本地 Go 服务。联调 Spark 上的 GPU 时选 `bioBox-remote-debug`，断点仍在 Mac 的 GoLand 中，Go 进程、SQLite 和两套计算工具都在 Spark。两个配置都在编译 Go 主包前构建测试台和业务 Web。
- 发布包交付前先提交、再 `FORCE_PACK=1`，让 `BUILD_INFO.txt` 的 commit 对齐 HEAD。
- 发版入口是无参 `./git_tag.sh`（模板三段：`release` → `Build` → `RemoveOldRelease`）。Actions 在该结构内用 `ubuntu-24.04`（amd64）和 `ubuntu-24.04-arm`（arm64）做原生构建与六包内部完整性校验，最终仅发布两整合包 + `SHA256SUMS`；根 `./build.sh pack` 负责 Linux 打包。见[模板审计与恢复说明](docs/bb_build/release_template_audit.md)及[原生双架构说明](docs/bb_build/native_release.md)。

`pack` 只打发布包（不跑 GPU/pip）。`protenix` / `pxdesign` 只在仓库内 `bb_prefix/` 装/校验开发用运行时（uv + Python 3.14 + torch cu130，GPU 验证用，不是正式安装）。`all` 先打包再装两个 prefix。幂等：已就绪的步骤跳过；`FORCE_PACK=1` / `FORCE_PROTENIX=1` / `FORCE_PXDESIGN=1` 强制重做。无参数的根 `./build.sh` 不调用这两条安装路径。

Protenix 与 pxdesign 封装各自独立。同机时两条 `host` 留空，本机 exec。硬件紧时可以只把其中一条或两条分到别的机器：对应 `cli_cfg` 的 `host` 填 ssh 目标，计算在那台机器上跑。本机没有 CUDA 不影响这边的封装。ssh 不存在、连不上或远端命令失败，只让这一条计算失败。安装脚本、run 包装和 API 方法都保留。

`tmp/`、`build/`、`bb_prefix/`、前端 `dist/` 和 `node_modules/` 都是可再生成产物，不进 git，也不能当成配置或权重事实。本次不删除 `tmp/`。CI 的 bun 只写 `oven-sh/setup-bun@v2` 的 `bun-version: latest`，仓库没有钉死次版本。本机 bun 1.4.5，`tmp/build-host.log` 里 `bun install v1.4.5` 安装后编过前端。

## 任务查询与只读步进

服务支持运行中查看当前业务阶段、只读回看历史步骤，并把业务状态数组与引擎调度诊断分开。页面启用条件、API 查询、关联排障及取消/恢复边界见[任务操作说明](docs/bb_service/task_operations.md)；release 不加载调试页。

## 当前套件与版本机制边界

- 当前仅包含两套硬编码套件：`protenix`（默认 `v1`、`use_msa=false`；`cli_cfg.protenix.version_runtimes.v2.binary` 默认为空并拒绝未配置启动）与 `pxdesign`（固定 `PINNED_PROTENIX_REF=d18aa1daadd02a001b32bc7fa2278fc8a2f8f025`、`preview`、`use_msa=false`）。
- 暂未建立任意多套件或同名多版本目录轴；扩充新套件需同步更新 `bb_build/pre_build_config_template.yaml`、`bb_suites/<suite>/`、`scripts/suites/<suite>/`、`scripts/linux_release_pack.sh`、`scripts/suites/protenix/install_prefix_protenix.sh`、`scripts/suites/pxdesign/install_prefix_pxdesign.sh`、`example_files/install_bioBox.sh` 与 `scripts/install_common.sh`。

## 两套 Python 环境不可合并

`protenix` 用最新上游；`pxdesign` 链依赖官方钉死的 Protenix v0.5.0+pxd。两者始终是独立 venv：独立模式各自安装；同机整合安装放在安装前缀的 `runtime/` 下（默认 `$HOME/.bioBox/runtime/`），这不是两条命令必须在同一台机器上的配置约束。

更多实现口径见 [系统设计](docs/bb_service/design.md)；机器验收记录见 `docs/bb_build/acceptance_*.md`。

## 验证码日志与可选邮件

验证码实际生成后无条件写服务 INFO，邮件为独立可选能力，失败如实返回。配置、迁移、日志权限与排障边界见[操作说明](docs/bb_service/verification_delivery.md)。

## 当前发版基线与安装实测

- **已发布基线（重构前）**：`v0.0.2` 与 `v0.0.3` / `latest`（commit `37fb324`）按重构前命名（`protenix_service`）已在 GitHub 发布；`main` 当前提交 `2473e4e`（`Update LICENSE`，BSD→MIT）。历史 `v0.0.2` 过程、命令与未覆盖项见[v0.0.2 发版与正式安装实测记录](docs/bb_build/acceptance_release_v0.0.2_20261120.md)，此前矩阵记录见[验收矩阵与证据](docs/bb_build/acceptance_product_matrix_20261119.md)。
- **当前工作树（`bb_` 体系重构）**：源码、构建配置、脚本与文档已整理为 `bioBox` / `bb_*`（Go 包全量 `bb_` 前缀、`build_srcs/` 子模块路径、默认产物 `bioBox`）结构（本地未提交、未发版）。后续按官方 GitHub Assets 就位与验收的计划、标准及职责划分见[官方资产验收计划（v0.0.2）](docs/acceptance_plan_official_assets_v0.0.2.md)，当前交付与接续快照见[交付与资源配置](docs/bb_build/release_delivery.md)。

资源准备、上游下载边界与本地验收见[资源准备契约](docs/bb_upstream/resource_preparation_contract.md)。
