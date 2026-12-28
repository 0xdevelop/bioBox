# 安装规则

用户向的安装步骤以本页为准。根目录 [README.md](../../README.md) 只保留入口。计算套件包装与双环境见 [计算套件](suites.md)；单包说明见 [docs/bb_upstream](../bb_upstream/)。

## 两种用法

两种用法互不干扰：

- **独立使用**：只装 Protenix 或 PXDesign 命令行工具，不启动 Go 服务。
- **与 Go 服务一起安装**：用 API 整合包安装 `bioBox`，运行时放在安装前缀的 `runtime/` 下。

默认整合安装目录是 `$INSTALL_HOME/.bioBox`（通常是该普通用户家目录下的 `.bioBox`），不是 `/protenix_service`，也不再默认用 `~/.local/share/bioBox`。`WEIGHTS_REUSE_FROM` 已退役；既有资源只改 `runtime/<app>/conf/<app>.env` 的根路径，或对既有目录做软链接，不复制。

## 宿主检查与安装

本页说明当前源码的 Linux `pack` 交付约定。已发布的 `v0.0.14` 仍使用旧版宿主检查脚本，未单独提供 `prepare_runtime_tools.sh`，也没有 `example_datas/`，请以该版本随包说明为准。本机 `build/local/<mode>/` 下的 ZIP 不带安装入口和宿主检测脚本。源码仓库的开发环境由 [prepare_runtime.sh](build.md#开发环境准备) 单独准备。

| 所在目录 | 只读检查 | 安装入口 |
| --- | --- | --- |
| 独立单产品包根目录 | `./scripts/check_host_env.sh` | `install_protenix.sh` 或 `install_pxdesign.sh` |
| API 整合包根目录 | `./check_host_env.sh` | `install_bioBox.sh` |

`check_host_env.sh` 无参数或传 `check` 时默认只读检查宿主，缺项返回非零，输出隐藏本机路径，旧参数 `install` 会被拒绝。整合包根目录只提供宿主检查。`prepare_runtime_tools.sh` 随各套件的 `scripts/` 交付，由套件准备脚本调用。

- **驱动或 CUDA 检查失败时，先处理宿主环境。** 安装流程在准备用户工具前停止。即使 `nvcc --version` 显示 CUDA 13.x，也要单独确认 `nvidia-smi -L` 能列出 GPU。若该命令[返回 9](https://docs.nvidia.com/deploy/nvidia-smi/index.html)，驱动未加载。可用 `modinfo -k "$(uname -r)" nvidia` 核对当前内核的模块。查到模块只能说明模块存在。
- **uv 和 Python 按套件版本准备。** 显式指定 `HOST_ENV_PREFIX` 为某个版本目录时，单独检查还会核对该目录内的工具。缺少工具可继续运行安装器。安装和更新按包内 `BUILD_INFO.txt` 的 `uv_version`、`python_version` 选择精确版本。版本记录缺失、重复或格式错误时会停止，请检查下载包是否完整。版本维护见[构建手册](build.md#uv-和-python-版本)。只复用本套件本版本目录内符合要求的工具，其他项目或全局安装的同名工具不参与选择。
- 安装器按 [Astral 的指定版本入口](https://docs.astral.sh/uv/getting-started/installation/) 准备 uv，按 [Python 补丁版本](https://docs.astral.sh/uv/concepts/python-versions/) 查找和安装解释器。每次补装后都复核实际版本。安装或更新失败后可重试原操作。已通过核验的当前版本可复用，未完成的候选版本会重新准备。
- 每个套件的直接依赖、间接依赖和构建约束随包锁定。安装仍需访问软件源，源码包还需要本机编译条件。若提示清单缺失、摘要不符或平台不匹配，先核对架构和下载包，再重新完整解压。不要从其他版本补拷清单。运行资源按[资源状态与复查](#资源状态与复查)单独检查。

### 宿主更新渠道

脚本按机型和系统给出建议，不指定驱动版本、不添加软件源。已发布的 `v0.0.15` 在 ARM64 主机的驱动检查失败时，会直接列出 Spark 驱动安装命令，请勿仅凭架构照抄。

- **DGX Spark** 使用基于 Ubuntu 的 DGX OS。脚本通过 ARM64 机器的 DMI 产品名或设备树型号识别 Spark。Founders Edition 按 [NVIDIA 官方指南](https://docs.nvidia.com/dgx/dgx-spark/os-and-component-update.html) 优先在 DGX Dashboard 检查系统和驱动更新。其他厂商的设备按整机厂商说明处理。只识别出 DGX OS 时，按对应机型和系统版本查阅指南。
- **普通 Ubuntu** 可用 [Ubuntu 官方工具](https://ubuntu.com/server/docs/how-to/graphics/install-nvidia-drivers/) `ubuntu-drivers list` 查看适用驱动。其他 Linux 发行版按各自的驱动指南处理。
- **CUDA 工具链** 先检查 `CUDA_HOME` 和 `PATH` 指向的 `nvcc`。如需安装，请核对发行版和平台。[NVIDIA 的 Linux 指南](https://docs.nvidia.com/cuda/cuda-installation-guide-linux/) 分别列出 x86_64、ARM64 SBSA 与 Jetson 的要求。

## 独立单产品包

公开 Release 不附带独立 `protenix_*` / `pxdesign_*` zip；若使用内部打出的单产品包，解压后在包目录执行安装脚本。

系统需要 NVIDIA 驱动和 CUDA 13 工具链（`nvidia-smi`、`nvcc`，默认 `CUDA_HOME=/usr/local/cuda-13.0`）。[uv](https://docs.astral.sh/uv/getting-started/installation/) 和 Python 按上述用户工具规则处理。安装软件依赖需要网络，模型资源默认关闭自动下载。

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
| `update` | 用当前包升级。新版本运行环境准备失败不影响原版本，配置和权重保留 |
| `rollback` | 回到上次切换前的版本。成功后再执行保持当前版本，下一次升级才会产生新目标。 |
| `uninstall` / `uninstall --purge` | 卸载程序保留配置和权重 / 连同配置和权重一起删除 |
| `status` | 版本、提交和本地运行环境自检结果 |

换安装目录：`PROTENIX_PREFIX=/dir`（或 `PXDESIGN_PREFIX=/dir`）。安装后目录含 `bin/<app>-run`、`conf/<app>.env`、`data/`（权重）、`releases/<版本>/`（每版一套 venv，`current` / `previous` 符号链接指向）。独立包只准备运行环境。执行时仍受资源协调器和完整性检查约束，独立模式未做实机验收。

成功条件：退出码 0、输出目录有 `.cif`、无 `ERR/`、GPU 有占用。详细步骤见各包内 `README.md` 与 [计算套件](suites.md)。

## 整合包

在 [GitHub Release](https://github.com/0xdevelop/bioBox/releases) 中按架构选择 `bioBox_linux_<arch>_release_v*.zip`。当前源码的整合包包含服务二进制（前端已嵌入）、用户级 systemd 单元模板、`install_bioBox.sh`、`check_host_env.sh`、`example_datas/` 和 `runtime/protenix`、`runtime/pxdesign`。安装与更新均由 `install_bioBox.sh` 按清单调用各套件安装脚本。

包内不含 `conf/config.yaml`。首次启动时若安装目录还没有该文件，由程序按缺省生成（端口从 17168 起，只绑 `127.0.0.1`，运行时路径相对安装前缀）。仓库里的 `example_files/config_example.yaml` 仅供参考。整合包安装和更新均保留已有配置。

新包的示例索引是 `example_datas/INDEX.md`，上游文件在 `example_datas/files/`。服务启动后，可在安装目录执行 `./example_datas/bbcall.sh --check`。该检查需要 `curl` 和 `jq`，只检查本机公开 JSON-RPC 方法 `test`，不提交计算任务。仓库中的 [开发命令](debug.md#本机匿名检查) 仍用 `example_test/`。

### 前置条件

- 用即将运行服务的普通用户执行安装脚本。不要用纯 root 登录安装。不自动创建专用用户。
- NVIDIA 驱动与 CUDA 13 工具链（`nvidia-smi`、`nvcc`，默认 `CUDA_HOME=/usr/local/cuda-13.0`）由宿主提供。缺少系统项时检查失败，脚本不会自动执行 `apt`。
- 工具根目录为 `<安装前缀>/runtime/<套件>/releases/<版本>/runtime/uv/`。检查只认其中的 `uv` 或 `bin/uv`、`python/` 下的托管解释器和本地 `cache/`。不会执行 `UV`、家目录或 `PATH` 中的其他 uv，也不沿用外部 Python 或缓存目录。只读检查不创建目录。安装使用 [Astral 指定目录安装](https://docs.astral.sh/uv/reference/installer/#unmanaged-installations)，不改用户的 shell 配置。
- 创建 Python 环境时，uv/pip 可能需要联网。安装和更新不会下载模型资源，也不会修改资源下载开关。环境自检和资源检查分开进行，详见[计算套件](suites.md#资源准备入口)。

### 安装

```bash
./check_host_env.sh
./install_bioBox.sh
```

默认前缀 `$INSTALL_HOME/.bioBox` 使用用户单元 `bioBox.service`。单元目录默认为 `~/.config/systemd/user/`。普通用户直接执行脚本且设置了 `XDG_CONFIG_HOME` 时使用 `$XDG_CONFIG_HOME/systemd/user/`。菜单 5 的 `user unit` 显示实际路径。

使用自定义前缀时，检查和每次操作都指定同一个独立绝对路径。目录不能互相嵌套，也不能通过符号链接指向另一套安装。新单元名为 `bioBox-<安装路径 SHA-256 的前 16 个十六进制字符>.service`。旧自定义安装若仍由 `bioBox.service` 唯一指向，继续沿用原名。

按路径命名的单元只能交给声明支持这种命名的主程序维护。首次升级后，旧备份可能无法直接回退。检查方式和处理步骤见[跨版本接管](online_update.md#跨版本接管)。

```bash
BIOBOX_PREFIX="$HOME/.bioBox-test" ./check_host_env.sh
BIOBOX_PREFIX="$HOME/.bioBox-test" ./install_bioBox.sh
```

**并行运行前先配置不同端口。** 服务名分开后，各进程仍在同一台主机监听。请提前在新前缀的 `conf/config.yaml` 配置空闲端口，核对存储、作业目录和工具路径均归本套所有。安装脚本保留已有配置，不分配端口。缺省端口仍为 `17168–17173`。

安装时把 `ExecStart` 和 `WorkingDirectory` 写成已解析的绝对路径，用 `systemctl --user` 管理，不写 `User=`，`WantedBy=default.target`。未授权 linger 时，用户级单元只在该用户登录后启动，会话结束会停止。

开机未登录自启需要一次明确授权（脚本不会在没有授权时偷偷 sudo）：

```bash
sudo loginctl enable-linger "$USER"
```

授权一次即可。也可以在首次安装时用该普通用户执行 `sudo ./install_bioBox.sh`。脚本取 `SUDO_USER` 作为属主，家目录、安装前缀、用户单元都落在该用户下，Python/uv 仍以该用户运行，并在这次授权下 `enable-linger`。sudo 只用于这次授权，不把文件写到 `/root`，也不改装系统级服务、不向 `/etc/systemd/system` 写单元。纯 root 且没有有效 `SUDO_USER` 会被拒绝。不要用 `User=root`。

五个菜单共用安装检查。主程序须可执行，`ExecStart` 和 `WorkingDirectory` 必须唯一且指向同一前缀，用户管理器加载的单元文件和工作目录也必须一致。服务停止或缺少资源不影响已安装的判断。只有预置配置时仍可首次安装。归属不明时停止操作，菜单 5 显示冲突，不引用其他实例的运行状态。请核对当前用户、前缀、单元文件和 `systemctl --user show` 的结果。

| 菜单 | 作用 |
|------|------|
| 1 install | 首次安装时部署主程序和包内清单列出的套件，启用并启动用户服务。已安装时显示安装路径和当前版本，询问是否改为更新。确认后直接执行菜单 2。 |
| 2 update | 未安装时提示先选 1 并退出。已安装时用当前解压包更新主程序、用户单元和清单列出的套件。准备环境时可能联网。更新后重启服务，保留配置和 linger 设置。 |
| 3 uninstall | 确认后只删除本套用户单元和整个安装目录，含配置、数据、日志、运行时和权重。同一用户还有其他 bioBox 单元时保留 linger。 |
| 4 rollback | 只回退已安装清单中有 `previous` 的套件，保留主程序和配置。按目标版本的工具归属核验 Python。没有目标、取消或自检失败都不会停服。成功后重复执行不会切回原版本。 |
| 5 status | 查看安装路径、用户单元、服务运行状态、linger、运行环境和资源摘要。 |

菜单 5 和服务的 `resource.availability` 都会检查受管套件的安装标记、`current` 目标和 Python 实际路径。声明 `uv_scope=release` 的版本只能使用本版本的托管 Python。旧整合版本没有这一声明且没有自己的 `runtime/` 时，仍可使用本实例的共享工具。解释器失效或指向其他套件时，仅该套件显示运行环境未就绪。请核对当前版本或用完整包更新，补充业务资源无法修复解释器归属。日常查询不执行套件命令，跨套件硬链接另见[隔离验收](suites.md#检查整合安装的套件隔离)。

从菜单 1 转入更新或直接选 2 都只确认一次。在确认提示处拒绝、留空回车或遇到 EOF 时，脚本显示「已取消」，保留脚本并返回 `0`，没有执行更新。

首装、更新、卸载和运行时回退时，脚本用 `flock` 锁定该安装目录，与主程序的 `update`、`rollback` 互斥。若提示无法锁定，请检查系统是否提供 `flock`，并等待该目录上的维护操作结束。菜单 5 仍可查看状态，其他安装目录可以独立维护。

菜单 1、2 在准备环境和停服前核对解压包。带[内置构建记录](build.md)的主程序可静态核对根目录 `BUILD_INFO.txt` 及各套件的 `runtime/<套件>/BUILD_INFO.txt`。安装脚本不运行候选程序，记录不符、清单缺失、资源集合归属错误或套件安装脚本缺失时停止。可在可信安装目录中执行 `./bioBox version --build-info` 查看这份主程序编译时的记录。旧版 `v0.0.22` 没有这一输出。

菜单 4、5 只看安装目录。单独在线更新主程序后，留存的整包清单可能与当前主程序不匹配。此时脚本明确提示，按本实例各套件的安装标记检查，跳过无法确认归属的资源映射。实际运行环境由各套件的 `current` 决定。

脚本还会核对主程序与清单里的 `user_unit_by_prefix_binary_sha256`。带内置清单摘要的整合包以及按路径命名的单元都必须有这项摘要。默认安装和沿用 `bioBox.service` 的旧自定义安装可以使用未记录该字段的旧包。只要字段存在，重复、格式错误或文件不匹配都会在准备工具前退出。遇到提示时，请把可信的新版整合包完整解压到空目录，沿用原 `BIOBOX_PREFIX` 重试，勿单独换文件或手填摘要。

宿主检查通过后，脚本在安装目录暂存主程序、`BUILD_INFO.txt` 和 `UPDATE_LIST.txt`，复核通过后才准备套件。此后这三个文件只使用核验过的副本，退出时清理临时目录。其他安装材料仍从解压目录读取，请保留原目录直到操作结束。摘要用于发现混包，不能验证发布者身份。

### 安装进度与停服时机

首次安装和更新使用同一套准备步骤。安装器锁定安装目录，在各套件的版本目录里准备并自检环境，等全部准备成功后才切换。首次安装不会提前启用第一个套件。更新时，原服务在下载和构建期间继续使用原来的 `current`。安装器复核运行环境和用户单元后，才停服、切换各套件和主程序并重启服务。准备失败时旧服务保持原状。

若 Astral 安装器提示 `shadowed by other commands in your PATH: uv uvx`，表示终端直接输入同名命令时可能先找到另一份。无需卸载系统工具或调整全局 `PATH`。查看随后两行 `[host-env] 本套 uv` 和 `[host-env] 本套 Python`，可核对版本和实际选用的绝对路径。安装前缀请使用绝对路径。单独运行 `check_host_env.sh` 仍隐藏本机路径。

从 `v0.0.22` 起，整合包中各套件按版本独立保存 uv、Python、安装缓存和虚拟环境。uv 缓存从原来的 `<安装目录>/runtime/uv/cache/` 移到 `<安装目录>/runtime/<套件>/releases/<版本目录>/runtime/uv/cache/`。安装脚本显示实际路径，依赖安装采用 [uv 的复制模式](https://docs.astral.sh/uv/reference/settings/#link-mode)。配置和数据仍由各套件跨版本保留，见[套件配置](suites.md#包装入口)。

| 操作 | 依赖准备行为 |
| --- | --- |
| 重复安装同一份包，或只有主程序版本、提交、构建时间变化 | 逐个核对套件。运行环境一致且自检通过时直接沿用 `current`，跳过依赖下载和构建 |
| 套件源码、补丁、依赖、工具或环境策略变化，或自检失败 | 只为受影响的套件建新目录。可核验的本套工具和缓存复制到新目录，按新锁准备独立虚拟环境 |
| 首装、旧共享工具布局、缺少有效缓存记录或平台不符 | 按本包清单准备工具和依赖，不借用其他套件、用户或系统的安装 |
| 准备中断后在同一目录用同一构建重试 | 复核上次保留的工具和缓存，重新创建虚拟环境。uv 可复用已缓存的依赖，缺失部分仍需下载，源码包可能重新构建 |
| 回退后再装刚回退掉的包 | 从当前环境重新判断。不会直接启用已经脱离 `current` 和 `previous` 的旧目录 |

**整套沿用。** 安装器在准备和启用时均核对套件构建记录和依赖锁。只有当前已启用的独立环境能跨主程序版本沿用。两个正式构建除 `version`、`commit`、`commit_head`、`build_time` 外的字段必须相同，锁文件必须逐字一致。准备时还核对本套 uv 和 Python 的实际版本、解释器归属、已装依赖和命令入口。套件保留原目录名及其真实构建记录，因此菜单 5 显示的套件版本可能早于主程序。新建候选必须与本次整包完全对应。

**重建时复用下载。** 成功准备后，安装器在该版本的 `runtime/uv.sha256` 记录本地工具和缓存条目的摘要。下次重建先核对当前套件的安装位置、平台、构建记录及依赖锁，再复制私有工具和缓存，在候选目录里校验并丢弃损坏项。uv 使用原有安装步骤和新锁按需补齐，可能访问软件源查询元数据或重新编译源码包。新旧版本的可写文件相互独立，磁盘需容纳新环境和缓存副本。旧版（含 `v0.0.23`）没有这份成功安装摘要，健康环境仍可整套沿用，首次必须重建时可能重新下载。

**失败后重试**时，请保留解压目录，沿用原安装入口。首次安装选菜单 1，已有安装选菜单 2。`v0.0.22` 发布包发生准备失败时会连同候选目录清除缓存，后续版本无法找回已删除的下载。

当前脚本在准备步骤失败时，将该套件的私有 uv、托管 Python 和缓存暂存到本套件的 `releases/.uv-retry/`。整包准备中止时，前面已准备好但尚未启用的套件也各自暂存一份。每套件最多一份，未完成的虚拟环境会清除。重试时按安装位置、套件、目标目录、构建记录、依赖锁和本地内容复核 SHA-256，通过才移回原位置。校验不符时重新准备该套件。摘要错误的步骤不会保留本套缓存。此机制适用于脚本捕获的失败，不能保证断电恢复或单个文件断点续传。

锁文件有独立的 SHA-256。uv 按锁中的 `--hash` 校验原始发行包，Git 来源按锁定的提交安装。uv 可能只保留解包内容，本地缓存摘要只能发现相对上次记录的变化，不能还原原始 wheel 的 SHA-256。整套沿用时不会逐文件重算虚拟环境的摘要。以上下载指工具和 Python 依赖，与模型和数据的[资源状态](#资源状态与复查)分开。

从使用共享工具的旧整合包升级时，仍按菜单 2 更新。保留的旧版本可借助原有 `runtime/uv/` 回退。升级成功且淘汰旧回退版本后，脚本核对所有保留版本，确认无需共享工具才清理。归属不明、出现额外文件或仍有旧版依赖时保留原目录。请勿手动删除。

每步开始时显示套件名、`step` 和日志位置。Protenix 与 PXDesign 共用依赖安装脚本。`torch` 和 `wheels` 步骤在交互终端中原地刷新同一行。以下示例中的数字只对应正在下载的一个文件。

```text
[#####-----] 51% 2s 下载 exampledl 3.62/7.00 MiB 1.8 MiB/s ETA 00:02
```

示例中本步已用 2 秒，`exampledl` 共 7.00 MiB，已下载 3.62 MiB。速度根据 `uv` 报告的传输量变化约每秒估算一次。样本不足时显示 `-- MiB/s`，有正速率时才估算剩余时间 `ETA`（分、秒）。窄窗口优先保留包名、百分比、传输量和速度。

- **文件进度**来自同一次 `uv pip install`，由系统的 `script` 和 `stty` 提供伪终端。并发下载时显示当前画面中总量最大的文件，切换包名后重新估算速度。
- **已确认包数**用于只有整包事件的情况，例如缺少伪终端工具时。分母为 `Resolved` 报告的总包数，分子为按包名去重的 `Downloaded` 数量。没有可靠分母或尚无完成事件时，只显示已知状态。约 15 秒没有新消息时提示等待。`v0.0.22` 只统计包数，下载大文件时可能一直显示 `0/1`，无法据此判断网络是否停滞。
- **本步 100%** 只在命令、日志写入和进度输出全部成功后显示。文件传完仍可能校验失败，此时保留命令退出码。

重定向、管道和不支持光标控制的终端只输出步骤摘要。本机步骤日志保留诊断信息，过滤终端刷新帧。依赖安装和[运行资源状态](#资源状态与复查)分别检查。

按实际清单依次显示 `torch`、`wheels`、`sdist`、`git` 和套件自身的安装步骤。没有对应依赖的步骤会跳过。`git` 步骤确认 Git 退出 128 且 curl 92 报告 HTTP/2 流中断时，安装器只重试当前命令一次，日志保留两次记录。摘要不符、权限错误、提交不可用或无法确认原因时直接报告失败。脚本不会改动软件源、Git 全局配置或锁定版本。

每步开始时会打印本机日志路径。整合安装的日志位于 `runtime/<套件>/releases/<版本>/logs/install_<步骤>.log`。准备失败时，终端显示命令退出码和已识别的错误类别。脚本将步骤日志移至 `runtime/<套件>/logs/`，打印失败步骤保留后的实际日志路径，再清理未完成的版本。下次失败会替换同名文件，排查时请核对时间。独立安装以各套件的安装目录为起点。原始日志可能包含本机路径和软件源地址，仅供本机排查，对外反馈前请脱敏。

旧安装（如 `v0.0.17`）只记录套件名时，脚本只报告服务和运行环境。若连名单也没有，只识别安装目录中 `runtime/<套件>/.installed_by` 内容与目录名一致的套件。没有资源摘要时，资源是否就绪仍未确认。

### 如何看安装结果

**先看服务，再按套件分别看运行环境和资源。** `用户级服务 bioBox.service 正在运行` 只表示用户单元处于 `active`。若显示 `未确认 bioBox.service 正在运行`，先按报告中的 `service status` 命令[查看服务状态](#服务状态与安装目录)。同一套件即使显示 `资源校验通过`，只要还显示 `运行环境未就绪`，对应功能就暂不可用。

**摘要退出码与安装脚本退出码分开判断。** 当主程序可执行且配置文件非空时，脚本只为声明了资源集合的套件调用 `resource status <集合 ID> --summary`。集合为空的套件只检查运行环境，不提示下载。安装或更新成功后，某个集合的摘要返回 `3` 或 `1` 不影响其他集合的检查，安装脚本仍返回 `0`。

看到「暂不可用」时，留意同一集合后面有没有「资源检查失败」或「资源状态命令异常退出」。有这两类提示时，先排查检查命令报出的错误。

| 报告中的提示 | 摘要退出码 | 如何判断 |
| --- | --- | --- |
| `资源校验通过` | `0` | 当前集合通过资源检查。还需看该套件的运行环境。 |
| `暂不可用` 且检查无报错，例如 `缺少 … 项资源，下载已关闭` | `3` | 资源尚未就绪。按该集合的「查看详情」核对实际状态。运行环境已安装且仅缺资源时无需再次安装或更新。按下文区分文件和配置的复查方式。 |
| `资源检查失败（退出码 1）` | `1` | 按「查看详情」核对配置和文件校验结果。检查失败时不能据此判定缺了哪些文件。 |
| `资源状态命令异常退出` | 其他非零值 | 记录集合 ID 和报告中的退出码，检查状态命令的错误信息。 |
| `资源状态尚未确认` | 未执行 | 主程序不可执行或配置文件尚未就绪。首次启动时由服务生成配置，先检查服务状态和 `conf/config.yaml`。 |

普通 `resource status` 查询成功时返回 `0`，即使结果为 `download_disabled`。缺项数量按本次检查的 `missing` 列表计算。终端详情和重定向的 JSON 可能含本机路径，JSON 还可能含确认指纹。对外反馈时只摘录脱敏摘要和退出码，勿直接转发完整日志或 JSON。

**旧套件退出码 `10` 来自运行环境安装。** `v0.0.17` 没有 `--summary`。若看到该版的「本次运行时安装未完成」或当前脚本的「旧套件退出码 10」，说明服务可能已经启动，但列出的套件没有切换到新版本。整合安装脚本会保留自身并返回 `10`。请保留解压目录，处理报告中的问题后再选菜单 2 补完更新。仅有摘要退出码 `3` 时无需走这条旧版流程。

### 资源状态与复查

安装、更新和菜单 5 使用同一份报告。先看受影响的集合，再按「查看详情」核对本机状态。管理员也可从业务页的资源面板进入「资源管理」，查看对应集合的缺项、来源标记和分片。普通成员及外部调用方使用[可用性摘要](../bb_service/ability_resource.md#31-resourceavailability)。

1. 看到 `[缺少有效来源]` 时，请发布方核对清单，或由管理员核对本地文件。缺来源的项数包含在缺项总数内。只要还有一项缺失且来源无效，整组都不能下载，其他集合仍独立检查。
2. `download_disabled` 表示本次读取的配置关闭了下载，可能同时存在缺来源的情况。管理员核对该集合的策略。仅当状态允许准备时才显示确认操作，详见[资源准备入口](suites.md#资源准备入口)。
3. 仅资源文件变化时，刷新功能状态即可重新校验。若修改了安装前缀的 `conf/config.yaml`，本机命令下次执行就会读取新配置。管理页和外部调用使用服务启动时加载的配置，请重启对应的用户服务后再复查。
4. 资源 `ready` 只表示文件通过校验。运行环境未就绪时仍需检查套件安装。资源检查不会重复应用运行环境补丁。

服务启动时在本机日志中按套件记录检查结果和缺失文件名。后续查看或提交时重新检查，结果有变化才再记录。安装、登录、刷新和业务提交均不会自动下载缺失的运行资源。

### 失败恢复与脚本清理

**菜单 2 整包更新**在停服前核对各套件的 `current` 和 `previous`，把原回退链接及 `bin/runtime_env.sh`、`bin/<套件>-run` 备份到本次更新的暂存目录。准备阶段出现 `10` 以外的非零退出码，或者停服失败，脚本会中止更新并清理本次尚未启用的候选目录。

- 假设当前运行 B，可以回退到 A。升级 C 时，即使第一个套件已切换，A 仍会保留到整包重启并确认用户服务处于 `active`。确认成功后，切换到 C 的套件保留 C 和 B，清理更早版本。
- 若其他套件切换、更新清单执行或重启失败，脚本尝试恢复原主程序、`BUILD_INFO.txt`、用户单元、运行时链接和入口文件。原来没有的清单或入口会移除。同版更新即使没有切换版本，也会恢复入口。恢复成功后仍运行 B，选择菜单 4 仍可回退到 A。
- 无法确认服务已停止时，脚本不会继续切换。恢复不完整时，不会启动版本混杂的服务。请保留终端提示的暂存目录和解压包，先用菜单 5 核对服务、版本和入口。此处的恢复针对脚本检测到的失败，不提供断电后的自动恢复。

**菜单 4 运行时回退**只列出有 `previous` 的套件。只更换主程序时保留上一次运行时回退点。部分套件换版时，沿用原环境的套件不参与这次回退，避免退到更早的版本。确认后调用目标套件的 `status --previous`，检查安装标记、`current` 和 `previous` 指向的版本目录及上一版本的运行环境。任一目标无效、无法确认服务状态或停服失败，脚本都不会切换版本。原本停服的实例在回退后仍保持停服。主程序的回退请看[在线升级](online_update.md#回退目标与失败恢复)。

- **回退成功**时，脚本将每个目标套件的 `previous` 链接原子重命名为 `current`，保留版本目录。原本运行的服务还要通过启动后的运行状态检查。从 A 升到 B 后回退，套件回到 A，主程序仍为 B。若两个包的版本号相同，可在菜单 5 核对套件版本目录名中的提交号前 12 位。再次选择菜单 4 会提示没有可回退的运行时，服务不会重启。
- **重新升到 B** 时，用 B 的完整解压包选择菜单 2。B 的同名目录若已脱离 `current` 和 `previous`，重建前会清理该目录，按上面的规则复用 A 的可核验缓存。切换成功后，A 再次成为回退目标。[ARM64 旧版整合包实测](../bb_build/acceptance_install_timing_20261228.md)记录了改动前的耗时。
- **切换或启动失败**时，脚本尝试按本次快照恢复每套运行时的两个链接。全部核对一致后才重新启动原本运行的服务。即使恢复成功，本次回退仍返回非零退出码。保留解压目录，排除故障后再选菜单 4，目标仍是先前选中的版本。
- **恢复不完整**时，先用菜单 5 和下方的服务状态命令检查。若链接恢复失败，脚本不会启动混合版本。请核对各套件的 `runtime/<套件>/current`、`previous` 和版本目录。若原版本也无法启动，请先排查并恢复原服务，再重试。

上述规则取决于当前执行的解压包脚本。`v0.0.18` 的脚本仍会互换两个链接。对已经用旧脚本回退过的安装，先核实链接指向，旧链接本身没有记录上一次操作的方向。

**发布包清理**只在安装、更新或卸载成功后删除本次运行的 `install_bioBox.sh`。其余解压文件、解压目录及其父目录、原始 ZIP 均保留。失败、取消或提前退出（包括退出码 `10`）时，脚本也保留。

**使用已发布的 `v0.0.14` 时**，请先单独建一个空目录，在其中解压，再进入 `bioBox/` 运行脚本。旧版清理会从解压目录的上一级递归删除文件名以 `bioBox` 开头的文件。直接解压到家目录可能误删已安装的主程序和用户单元。

### 服务状态与安装目录

菜单 5 需要解压目录中仍有安装脚本。脚本已清理时，可直接查服务。下列命令适用于默认安装，自定义安装请用安装报告的 `service status` 命令，或通过 `systemctl --user list-unit-files 'bioBox*.service'` 查找单元名后核对 `WorkingDirectory`。

```bash
# 普通用户
systemctl --user status bioBox --no-pager

# root 跨用户查看
systemctl --machine=<user>@.host --user status bioBox --no-pager
```

以下路径均相对于安装前缀（默认 `$INSTALL_HOME/.bioBox`），用户单元除外：

| 路径 | 内容 |
|------|------|
| `bioBox` | 服务二进制。升级备份为 `bioBox.bak_<时间戳>`，主程序回退前的保护副本为 `bioBox.rollback_<毫秒>`。 |
| `BUILD_INFO.txt` | 整合包的构建信息、主程序摘要、套件顺序和各套件的资源集合，随菜单 1、2 写入。 |
| `conf/config.yaml` | 服务配置；由程序在缺失时生成，安装脚本不覆盖 |
| `data/` | SQLite（`bioBox.db`）、作业目录 `cli_jobs/<task_id>/` |
| `logs/` | 服务日志 |
| `example_datas/` | 安装和更新只写入新包 `UPDATE_LIST.txt` 列出的示例文件，保留目录内未列出的本地文件。 |
| `example_test/`（旧版安装遗留） | 安装和更新均原地保留已有文件，新包不再向此目录写入示例。 |
| `runtime/protenix/` | `bin/protenix-run`、`conf/protenix.env`、`data/`（权重与 CCD）、`releases/<版本>/venv`、`current`、`previous` |
| `runtime/pxdesign/` | `bin/pxdesign-run`、`conf/pxdesign.env`、`data/`（权重、AF2/MPNN）、`releases/<版本>/venv`、`current`、`previous` |
| `runtime/<套件>/releases/<版本>/runtime/uv/` | 该版本的 uv、托管 Python 与安装缓存 |
| `~/.config/systemd/user/bioBox.service` | 用户级 systemd 单元的默认路径。自定义路径见[安装](#安装)。 |

当前 CLI 只在 bioBox 所在机器执行。`cli_cfg.protenix.host` 和 `cli_cfg.pxdesign.host` 均留空（`host: ""`），整合安装的 `binary` 指向本机 `<前缀>/runtime/<app>/bin/<app>-run`。`host` 非空时，`bb_cli_proc.Run` 拒绝启动对应命令，不会通过 SSH 分机执行。`protenix` 的 v2 需要授权权重，`cli_cfg.protenix.version_runtimes.v2.binary` 默认为空（未配置时直接拒绝，不回退 v1）。

## 前缀与身份

- 默认前缀是该普通用户家目录下的 `.bioBox`（`$INSTALL_HOME/.bioBox`），可用 `BIOBOX_PREFIX` 覆盖。
- 家目录以 `getent passwd` 为准，取不到再回退 `~用户名`，不用 `$HOME`（sudo 下常变成 `/root`）。
- 不自动创建专用用户。本人执行用当前用户；经 sudo 时取 `SUDO_USER`。纯 root 登录且没有有效 `SUDO_USER` 时直接拒绝。
- 进程、文件属主、Protenix/PXDesign 的 Python/uv/venv、`systemctl --user` 始终以该普通用户运行，不以 root 跑。
- sudo 只用于这次明确授权的事项（如 `enable-linger`），不把安装目录、配置、用户单元、runtime、Python/uv/venv 写到 `/root` 或 `/etc/systemd/system`。

## 用户单元与开机自启

- 固定只装用户级 systemd 服务，不装系统级服务，用 `systemctl --user`。单元里的 `ExecStart` / `WorkingDirectory` 在安装时写成已解析的绝对路径，不写 `User=`。
- 未授权 linger 时，用户级单元只在该用户登录后启动，会话结束会停。
- 开机未登录自启可用 `sudo loginctl enable-linger <普通用户>` 授权一次。脚本仅在以 sudo（带 `SUDO_USER`）首次安装时启用 linger。
- 升级不需要 root，只用 `systemctl --user` 重启，也不改 lingering。
- 卸程序、数据和用户单元不需要 root。`linger` 对整个用户生效。同一单元目录还存在其他 bioBox 单元时，即使用 sudo 卸载也保留该设置。最后一套仅在明确授权 sudo 卸载时执行 `disable-linger`。

## 配置

- 不把 `config_example.yaml` 拷进安装目录，也不覆盖已有 `conf/config.yaml` 或 `runtime/<app>/conf/<app>.env`。
- 首次安装若还没有 `conf/config.yaml`，留给程序启动时生成。
- 菜单 2 按发布包内 `UPDATE_LIST.txt` 只更新必要文件，不动 `conf/config.yaml`。自动更新项与需手动处理的配置见打包时生成的 `UPDATE_NOTES.txt`。
- 手动在线升级用安装前缀里的 `bioBox update` / `bioBox rollback`，读 `conf/config.yaml` 的 `update` 段，不自动升级。取包、校验、备份和回退见 [在线升级](online_update.md)。
