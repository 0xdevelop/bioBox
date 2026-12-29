# 计算套件

Protenix 与 PXDesign 的依赖、包装入口和安装脚本在 `bb_suites/`。它们不是 Go 领域包。上游源码在 `build_srcs/` 的 git submodule 里，不修改内部源码。单包说明与资源准备见 [docs/bb_upstream](../bb_upstream/)。整合包与独立包的安装步骤见 [安装规则](install.md)。

## 两套环境不可合并

`protenix` 按主仓 gitlink 固定的 `bytedance/Protenix` 提交打包，版本选择见[上游版本选择](build.md#上游版本选择)。`pxdesign` 链依赖官方钉死的 Protenix v0.5.0+pxd。两者始终是独立 venv。独立模式各自安装；同机整合安装放在安装前缀的 `runtime/` 下（默认 `$INSTALL_HOME/.bioBox/runtime/`）。这不是两条命令必须在同一台机器上的配置约束。

两套件使用同一份 [uv 和 Python 版本声明](build.md#uv-和-python-版本)，各自保留独立的虚拟环境。检查已安装的代码时，按该版本目录内 `BUILD_INFO.txt` 的 `python_version` 定位 `venv/lib/python<主版本>.<次版本>/site-packages`。旧安装没有版本记录时，只接受一个明确的 Python 3 库目录。回退后按回退目标的记录检查。

安装脚本使用包内源码快照和[本套件、本架构的依赖清单](build.md#套件依赖清单)。每个新版本在 `releases/<版本>/` 保存 `BUILD_INFO.txt` 与 `dependency.lock`。复用前先核对包与版本记录，再用本套 uv 离线读取虚拟环境，逐项比较版本和 Git 来源。缺包、多包或版本漂移都会取消复用，更新在单独的版本目录重新准备。`conf/pip-freeze.txt` 仅用于排查。

回退按目标版本自己的清单复查，检查失败保留当前版本。旧版本没有清单和摘要时沿用解释器归属及命令入口自检。清单记录下载文件的摘要，复用检查核对已安装软件包的元数据，无法证明本地编译结果逐字节相同。

## 包装入口

准备脚本和启动入口共用 `scripts/runtime_env.sh` 读取配置。安装时将它随入口放到套件的 `bin/` 下。更新保留原有 `.env` 文件。配置每行写一个 `KEY=value`，可加 `export` 前缀。带空格的值用单引号或双引号包住，注释单独成行。变量展开、命令替换和其他 Shell 表达式会中止当前步骤并提示行号。

启动入口只读取本套件模板中的配置项，包含路径、缓存和设备选择。准备阶段只读取该步骤需要的项。额外的字面量赋值会被忽略，`PATH`、`UV_BIN`、`BB_RUNTIME_PYTHON`、`PREFIX` 和 `VENV` 都不能通过套件配置改写。

- `bb_suites/protenix/protenix-run`：加载 `conf/protenix.env` 和当前版本的 venv，再执行上游 `protenix`。`pred` 未给 `-n` 时用配置里的 `PROTENIX_MODEL`。上游 `pred` 在样本出错时仍可能返回 0、只写 `<out_dir>/ERR/`；包装入口检测到 `ERR/` 就返回 3。
- `bb_suites/pxdesign/pxdesign-run`：同样加载对应 env 与 venv 再执行上游入口。

## 安装脚本

- 根目录 `prepare_runtime.sh` 要求显式选择 `protenix`、`pxdesign` 或 `all`，只准备开发环境，不下载模型资源。两套环境默认分别位于 `bb_prefix/protenix/` 和 `bb_prefix/pxdesign/`。`build.sh` 的任何构建模式都不准备套件环境。
- Linux 单产品包保留 `install_protenix.sh` / `install_pxdesign.sh`（`install|update|rollback|uninstall [--purge]|status [--previous]`）。`status` 检查当前版本，`status --previous` 只读检查回退目标。默认前缀分别是 `~/.local/share/protenix` 与 `~/.local/share/pxdesign`，可用 `PROTENIX_PREFIX` / `PXDESIGN_PREFIX` 覆盖，不需要 sudo。
- 两种包的工具都在 `<套件安装目录>/releases/<版本>/runtime/uv/`。整合包通过 `BIOBOX_PREFIX` 确定安装归属和资源状态目录，工具根目录由当前套件的实际版本目录确定。`BUILD_INFO.txt` 中的 `uv_scope=release` 表示该版本仅接受自己的工具。新建、复用、切换和回退都核对 `venv/bin/python` 的实际归属。缺工具或解释器越界会拒绝使用该版本。检查与回退旧整合版本时保留[历史共享工具兼容](install.md#安装进度与停服时机)。
- 整合包的 `install_bioBox.sh` 按 `BUILD_INFO.txt` 选择套件，通过 `runtime/<suite>/install_<suite>.sh` 管理各自的运行环境。安装与更新读取解压包清单，状态查询与运行时回退读取已安装清单。
- 内部准备脚本在仓库中为 `scripts/suites/<suite>/prepare_runtime_<suite>.sh`，打包后位于各套件的 `scripts/` 目录。`check_host_env.sh` 只做宿主检查，`prepare_runtime_tools.sh` 按需准备用户工具，并统一记录各套件的步骤和依赖下载进度。独立安装和整合更新共用 `install_common.sh` 的运行环境准备与切换逻辑。详见[安装进度与停服时机](install.md#安装进度与停服时机)。

### 检查整合安装的套件隔离

在 Linux 上完成安装或更新后，用安装用户在源码仓根目录执行以下只读检查。自定义安装目录时传入对应的绝对路径。检查复用安装目录锁，若有其他维护操作占用，请等它完成后再检查。

```bash
bash scripts/tests/check_install_update_restore.sh --installed-prefix "$HOME/.bioBox"
```

脚本按已安装清单检查至少两个套件的 `current` 版本，核对托管 Python 的真实路径、uv 和缓存归属，拒绝损坏或越出本版本的符号链接。按设备号和 inode 统计可写文件，跨套件共享数 `shared_between_suites` 和虚拟环境与工具目录之间的共享数 `linked_venv_tools` 都应为 0。允许同一缓存内部使用硬链接。检查不运行套件程序，不读业务数据，也不切换版本。保留历史共享工具的旧版本不能据此认定已隔离。

`bash scripts/tests/check_install_update_restore.sh --environment-only` 用临时目录验证安装、更新失败恢复和回退。Linux 还会模拟跨套件硬链接、依赖与缓存硬链接及越界符号链接。该模式不检查实际安装。

## 资源准备入口

整合包的安装报告使用安装目录中的 `bioBox` 查询状态。`status`、`prepare` 通过 `bb_resource.RunCLI` 使用 Go 控制器，`verify` 还会核对运行时版本和绑定。管理 API 的 `resource.status` 和异步 `resource.prepare` 直接调用同一个控制器。实际传输由 bioBox 的 Go 代码处理，没有执行 `bytedance/Protenix` 或 `bytedance/PXDesign` 仓库的下载脚本。

首次生成配置时，`bb_config/default_resources.go` 提供资源 ID、大小、摘要及可用地址。`bb_runtime_resource/contract.go` 规定当前受支持版本的必需项和路径。`scripts/update_upstreams.sh` 同步子模块和构建配置，预览会列出资源声明与校验材料的本地状态，但不会自动修改资源清单。已有安装保留 `conf/config.yaml`。升级时要分别核对新版本要求和存量配置。发布方在[上传前的整合包检查](../bb_build/native_release.md#上传前的整合包检查)中核实随包源码及默认清单的缺来源报告。安装后由现有控制器按本实例的生效配置和本地文件重新判断。

业务页使用 [resource.availability](../bb_service/ability_resource.md) 查询脱敏摘要。下面的本机管理命令以 Protenix 为例，PXDesign 对应的集合 ID 为 `pxdesign.preview`。第二条命令需要本次状态允许准备（`can_prepare=true`），并且操作人已确认当前清单。确认指纹只出现在机器读取的状态 JSON 或管理员查询结果中。

PXDesign 的两个 AF2 文件共用一份 5.20 GiB 的官方归档。新版本读取 v0.0.24 的配置时，仅为原装 `pxdesign-run` 中与旧版默认条目完全匹配的成员补上归档来源。下载开关、重试策略、显式路径、自定义来源及内容摘要均沿用安装方的配置，配置文件保留原样。下载已开启的实例重新查询并确认新清单即可。[归档与成员校验记录](../bb_upstream/resource_final_review.md#2026-12-29-pxdesign-af2)

```bash
bioBox resource --root <产品前缀> --env-file <已替换 @PREFIX@ 的 runtime env> status protenix.v1
bioBox resource --root <产品前缀> --env-file <env> prepare protenix.v1 --confirm <status 返回的 token>
```

- 安装报告显式传入 `--root` 指向安装目录。手动调用时，程序依次取 `--root`、`BIOBOX_PREFIX`、可执行文件所在目录作为前缀。默认的 `conf/config.yaml` 和 `data/resource_state/` 都相对于该前缀。直接运行解压包中的程序且未指定前缀时，可能在解压目录生成配置。
- `--env-file`（或 `PROTENIX_ENV_FILE` / `PXDESIGN_ENV_FILE`）：已经替换过 `@PREFIX@` 的 runtime env。不传时，只要 `<root>/runtime/<app>/conf/<app>.env` 存在就读它（由 `--root` 决定，不跟协调器二进制目录走）。若读到仍含 `@PREFIX@` 的模板，状态是 `misconfigured`，不会再收成 `unsupported`。
- `status` 对照当前配置检查本机文件。直接在终端查看时，一次列出检查结果、缺失路径、来源缺失标记和本地分片。重定向或通过管道读取时输出单份 JSON，`missing` 记录实际缺项，`missing_sources` 逐项列出没有有效下载来源的缺项，`file` 是从零开始的文件位置。`download_disabled` 与 `missing_sources` 可以同时出现，前者表示当前策略关闭下载，后者表示清单本身还不能执行下载。允许操作及分片状态的含义见 [resource.status](../bb_service/ability_resource.md#33-resourcestatus)。不要对外分享原始 JSON，其中可能包含本机路径和确认指纹。
- `prepare` 先查状态，文件已就绪就返回成功。下载关闭、任一缺项没有有效来源、文件校验失败或已有进程正在准备时，不询问确认，也不启动传输。终端仅在 `can_prepare=true` 时请求确认。非交互调用须显式确认当前清单。
- 交互终端在同一行显示文件序号、文件名、阶段、已传输量和总量，连续采样后显示速率。归档下载与成员提取分别计量。标准错误重定向时只按文件或阶段换行，标准输出仍可单独读取 JSON。管理页的「资源管理」自动跟踪同一记录，终端和管理页均可发起准备。
- 中断后先刷新状态，区分上次记录的进度和本地实际保留的分片。重新确认后才复核远端，来源变化可能需要从头开始。核对完整性后才会发布文件。
- `status <集合 ID> --summary` 输出单行脱敏摘要，重定向后仍为文本。普通 `status` 成功查到未就绪状态时返回 `0`，同一状态下摘要命令返回 `3`。完整的提示和退出码对照见[如何看安装结果](install.md#如何看安装结果)。

安装和更新先完成运行环境自检，成功后切换 `current`。环境自检失败会中止安装或触发更新恢复。后续资源检查发现缺项时，保留已经自检通过的环境。
