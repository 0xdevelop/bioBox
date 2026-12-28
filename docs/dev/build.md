# 构建、打包与发版

本页说明当前源码的构建与上传。运行模式和配置见 [调试手册](debug.md)，交付包的使用见 [安装规则](install.md)。[历史验收记录](../bb_build/) 只对应当时的版本。

**版本区别**　已发布的 `v0.0.14` 仍使用旧脚本，`build.sh all` 会执行 Linux 打包和环境安装。下文的本机构建、独立开发准备、上游版本选择和 `example_datas/` 约定均适用于开发中的源码。

## 入口

根目录 `build.sh` 只负责编译和打包。本机构建和 Linux 打包都不运行 `check_host_env.sh`，也不安装套件运行环境或用户工具。用法见 `./build.sh --help`。开发环境由 [prepare_runtime.sh](#开发环境准备) 单独准备。

构建使用 Go（版本见 `go.mod`）、C 编译器、Bun（构建前端与 test_ui）和 tar（收集示例文件）。本机 ZIP 在 Windows 上用 `7z`，在 macOS 和 Linux 上用 `zip` 和 `unzip`。

### 本机构建

`./build.sh`、`./build.sh all` 和 `./build.sh release` 都构建本机 release。`all [mode]` 与 `[mode]` 等价，模式可选 `release`、`test` 或 `debug`。构建使用本机平台和 CGO，不强制设为 Linux。

```bash
./build.sh                 # 本机 release
./build.sh all test        # 等同 ./build.sh test
./build.sh debug           # 本机 debug
```

`build/local/<mode>/` 下有主程序目录 `bioBox/`、两个 SDK 目录 `bb_sdk_server/` 和 `bb_sdk_client/`，以及分别生成的三个 ZIP。主程序包带 [`example_datas/`](#包内示例)。即使在 Linux 上，本机 ZIP 也不含 Linux 安装脚本、systemd 单元、`runtime/` 或 `check_host_env.sh`。

本机 `test` 模式在编译前执行 `go run scripts/gen_release_assets.go self-test`，检查发版约定。Linux `pack test` 不执行这项自检。

不经过 `build.sh` 时先跑 `./gen_test_ui.sh && ./gen_frontend.sh`（`dist/` 不进仓，缺产物时 `go build` 会失败），再 `go build -o bioBox .`。本地起服务的配置与端口见 [调试手册](debug.md)。

业务 Web 和调试台各自安装依赖，两个生成脚本都会从 [共享绘图目录](../../bb_common/bb_structure_cartoon/) 读取本地包。改动共享源码后，在 `bb_frontend/` 和 `bb_test_ui/web/` 分别执行 `bun install --frozen-lockfile --ignore-scripts && bun run typecheck && bun test`，确保两端都检查到新文件。

### Linux 打包

`./build.sh pack [release|test|debug] [linux_amd64|linux_arm64|both|*.yaml]` 生成 Linux 交付包。省略模式时用 `release`，省略目标时打两个架构。使用 `.yaml` 或 `.yml` 参数时，根脚本从路径中的 `linux_amd64` 或 `linux_arm64` 识别目标，按架构选择固化配置。

旧写法 `all [mode] <目标>` 仅在显式给出平台目标时按 `pack` 处理，例如 `./build.sh all test linux_arm64` 等同 `./build.sh pack test linux_arm64`。

```bash
git submodule update --init --recursive
./build.sh pack release linux_arm64
```

`pack` 在 `build/<mode>/` 组装各包，将 ZIP 写入 `build/upload_tmp_dir/`。每次 `pack` 都调用构建工具并重新生成 ZIP。Actions 仍传 `FORCE_PACK=1`，本地无需额外设置。整合包保留安装脚本、用户级 systemd 单元、`runtime/`、宿主检测脚本和 [`example_datas/`](#包内示例)。打包只收集安装材料，目标机上的安装与验收另行进行。

构建身份以产物自身的记录为准。用 `./bioBox version` 查看摘要，用 `./bioBox version --build-info` 导出完整的 `key=value` 记录。两者都不读取旁边的 `BUILD_INFO.txt`。本机包、Linux 整合包和 C 归档通过 `bb_build/build_common.sh` 使用 [Go 链接器的 `-X` 参数](https://pkg.go.dev/cmd/link)写入 `main.mBuildInfo`，包含产品、版本、模式、目标系统和架构、完整提交、工作树状态、时间及 Go 版本。打包的 debug 程序也保留构建时信息。直接 `go run .` 没有内置记录，导出时会提示并返回非零。

Linux 整合包还记录 uv 和 Python 版本、套件顺序、检查项，以及每个套件清单的 SHA-256。套件清单记录各自的源码提交和依赖锁摘要。独立套件交付的是源码与脚本，保留各自的 `BUILD_INFO.txt`，无需附带主程序。

整合包有两个计算时点。链接前，`main.mBuildInfoDigest` 固定上述构建记录的 SHA-256。链接后，`bb_pack_service` 调用 `scripts/gen_release_assets.go unit-binary` 检查[用户单元声明](online_update.md#跨版本接管)，再从同一打开文件计算主程序的 SHA-256。该值只追加到外部清单的 `user_unit_by_prefix_binary_sha256`，避免把文件自身的摘要编进文件。交叉编译无需执行目标程序，安装机无需 Go。这些检查可发现清单单独被修改或混包，不能证明发行者身份。

交叉编译 Linux 包时，默认编译器为 `x86_64-linux-gnu-gcc` / `aarch64-linux-gnu-gcc`，可用 `CC_linux_amd64` / `CC_linux_arm64` 指定。SDK 构建脚本通过编译器的 `-print-prog-name` 选择配套的 `ar` 和 `nm`，用于合并静态归档和检查符号。`tmp/`、`build/`、`bb_prefix/`、前端 `dist/` 和 `node_modules/` 都是可再生成产物，不进 git。

### 开发环境准备

仓库根目录的 `./prepare_runtime.sh <suite>` 只准备开发环境，不构建程序、不安装服务、不下载模型资源。必须显式选择 `protenix`、`pxdesign` 或 `all`。这里的 `all` 表示准备两套开发环境。省略选择会报错退出。`build.sh` 的旧单套件子命令 `protenix` 和 `pxdesign` 会报错并提示迁移到新入口。

只检查宿主时用 `./scripts/check_host_env.sh` 或 `./scripts/check_host_env.sh check`。两者都只读并输出脱敏结果，旧参数 `install` 会被拒绝。缺少系统级依赖时停止所有安装，包括用户工具。显式准备与交付安装共用内部脚本 `scripts/prepare_runtime_tools.sh`，系统项满足后才按需补齐用户工具。脚本分工见 [计算套件](suites.md#安装脚本)。

## uv 和 Python 版本

只在 [预构建模板](../../bb_build/pre_build_config_template.yaml) 顶部填写 `host_capability.uv_version` 和 `host_capability.python_version`。两项都要写到补丁号。执行 `bash scripts/gen_pre_build_config.sh all`，再按下节刷新依赖清单。核对并一并提交模板、两份架构 YAML、`bb_build/gen_runtime_versions.env` 和清单的实际改动。更新这两个版本无须同步子模块。

生成器从 Python 精确版本推导主次版本，供各套件使用。源码目录的宿主检查读取生成的两行版本记录。配置导出和发版前检查都会核对生成结果。打包时把精确版本写入整合包和每个套件的 `BUILD_INFO.txt`，安装端只读本包记录。各套件的 `BUILD_INFO.txt` 另记 `uv_scope=release`，用于区分旧整合包的共享工具布局。构建阶段不安装这两项工具。

升级后仍需分别验证两个架构的工具可用性、各套件依赖和旧环境回退。可先用 `bash scripts/tests/test_source_staging.sh` 验证生成与导出，用 `bash scripts/tests/check_host_env.sh --portable` 验证工具选择。两项都使用本地测试数据。

## 套件依赖清单

日常构建、Actions 和安装都使用已提交的清单。只有维护者变更工具版本、上游提交、依赖声明、CUDA 索引或补丁时，才在仓库根用模板指定的 uv 执行 `bash scripts/gen_pre_build_config.sh locks`。先确认子模块已检出目标提交。此操作会访问软件源，解析两个 Linux 架构，无须 GPU。常规 `all` 和上游预览都不会更新依赖版本。

| 维护位置 | 用途 |
| --- | --- |
| `build_srcs/<套件>/requirements.txt` | 读取子模块当前提交声明的直接依赖 |
| `bb_suites/<套件>/deps.in` | 补充直接依赖，Git 来源写完整提交 |
| `bb_suites/<套件>/deps.txt` | 解析时覆盖上游要求，逐项记录兼容原因 |
| `bb_suites/tools.txt` | 套件虚拟环境需要的构建工具 |
| `bb_suites/build.txt` | 仅为隔离构建解析的后端与工具约束 |

生成结果位于 `bb_suites/<套件>/locks/linux_{amd64,arm64}.txt`。审查依赖增删、精确版本、候选分发文件的 SHA-256 和 Git 提交。清单头还绑定套件、架构、工具版本、源码提交和输入摘要。普通行供 uv 安装，`# sdist` 标识源码包，`# build` 和 `# git` 分别供现有准备脚本提取构建约束与 Git 来源。

`pack` 在导出配置时核对选定架构的清单。文件缺失或输入变化时停止，请先确认变更是否符合预期，再决定恢复输入还是重新生成。每个套件沿用包内 `deps/<套件>.txt`，摘要写入同包 `BUILD_INFO.txt`。详见[上传前检查](../bb_build/native_release.md#上传前检查)。

## 上游版本选择

在 `bb_build/pre_build_config_template.yaml` 中为每个产品设置 `products[].source_ref`。只有显式执行 `scripts/update_upstreams.sh [--dry-run]` 才按 `.gitmodules` 中的 URL 解析目标。默认值 `latest` 取远端默认分支的 HEAD，不查 GitHub Latest Release。也可指定精确的 Git 标签名或完整提交 SHA。PXDesign 自身固定的依赖保持不变。

用 `./scripts/update_upstreams.sh --dry-run` 预览候选提交。预览只解析远端引用并读取本地材料，不下载候选提交、不切换子模块、不修改固化配置。输出会逐项列出上游仓库、`source_ref`、当前 gitlink 和候选提交。候选提交已在本地时，还会按清单报告资源下载逻辑、必需文件声明和运行入口的新增、删除、变化或未变化。候选对象不在本地时，这些路径标为未验证。预览同时报告两份架构配置和工具版本记录的差异，以及 bioBox 自有资源声明和校验材料的路径与本地状态。后者不会随上游同步自动修改，需单独复核和提交。

执行 `./scripts/update_upstreams.sh` 时，脚本先取得并验证两个候选版本，再切换检出并刷新两份架构配置和工具版本记录。若子模块有本地改动、gitlink 已暂存，或需要覆盖固化文件的未提交手改，脚本会停止。中断后可按原配置重跑。

脚本不自动提交。gitlink 变动时，核对上游依赖后按[套件依赖清单](#套件依赖清单)刷新。请核对模板、生成文件和 `build_srcs/protenix`、`build_srcs/pxdesign` 两个 gitlink，一并提交实际改动。构建和发版按主仓 gitlink 取源码，不自动查询上游最新版本。

## 包内示例

主仓保留 [`example_test/`](../../example_test/README.md) 下的 `README.md`、`bbcall.sh` 和 `params/`，开发命令和外部调用路径不变。本机主程序包和 Linux 整合包将这些材料放入 `example_datas/`。

主仓只在 `scripts/repo_src_defaults.sh` 头部维护上游示例来源清单，不保存镜像。构建时按锁定版本收集文件到包内 `example_datas/files/`，生成的 `example_datas/INDEX.md` 逐项列出来源仓库、提交和原始路径。

- 本机构建允许缺少子模块，仍带主仓自有材料。缺失项在索引中标明源码未检出，只列来源。已检出的子模块须与 gitlink 一致。
- Linux `pack` 要求两个子模块都已检出，且各自 HEAD 与主仓 gitlink 一致。缺失或不符时拒绝打包。

单产品包与整合包的 `runtime/<app>/` 共用套件归档。若锁定的源码快照含 `src/<app>/examples/`，打包时将其移到套件顶层 `examples/`。原有读取路径不变，快照内不再保留副本。

## 交付归属与扩展

构建和上传前检查共用 [预构建模板](../../bb_build/pre_build_config_template.yaml)。先看使用者最终拿到什么，再决定登记位置。

| 交付内容 | 归属 | 登记和检查 |
| --- | --- | --- |
| 主程序、用户级服务、安装脚本、示例和更新清单 | bioBox 整合包 | 两种模式都核对程序架构、构建信息及包内材料 |
| 客户端与服务端 C 归档 | bioBox 对外提供的独立 SDK | `sdks` 定义名称与 C 符号前缀，每项单独发包和链接 |
| `runtime/protenix/` | Protenix 套件 | `products` 定义源码、独立环境配置和离线检查项 |
| `runtime/pxdesign/` | PXDesign 套件 | 同上，另含该套件的补丁和固定依赖声明 |
| 编入主程序的外部服务客户端，例如未来的 UniProt API 封装 | 使用它的业务模块 | 随主程序交付，无独立 C 归档时无需登记 `sdks` |

PXDesign 自身环境对 Protenix 库的版本约束归 PXDesign。它与整合包中独立 Protenix 套件的 gitlink、安装目录和就绪状态分别管理。只有确实需要另一个套件一同交付且先打包时才声明 `bundle_requires`。

同类套件已有子模块、包装脚本、配置、依赖清单及说明时，在 `products` 下可按约定路径登记。下面是两行示例，未启用。

```yaml
  - {name: reader}
  - {name: reporter, bundle_requires: [reader]}
```

列表按打包顺序排列，前置项必须已声明。配置加载时拒绝缺项、自依赖和循环依赖。套件不能命名为 `uv`、`biobox`，也不能以 `bb_sdk_` 开头，避免与旧整合包保留的工具目录、主程序前缀和 SDK 冲突。省略的路径按 [构建配置](../../bb_build/config.go) 中的既有目录约定展开，`source_ref` 缺省为 `latest`，实际打包仍用主仓 gitlink。`patches` 只取本套件目录中列出的补丁。

需要资源检查的套件用 `check_set` 指定已实现的集合 ID，格式为 `<套件名>.<非空后缀>`。打包时将套件顺序写入整合包 `BUILD_INFO.txt` 的 `runtimes`，每个套件各有一行 `check_set.<套件名>=<集合 ID>`。省略 `check_set` 时保留等号并留空，安装时只检查该套件的运行环境。`UPDATE_LIST.txt` 必须且只能列一次 `BUILD_INFO.txt`。安装和更新沿用这份清单，无需另改安装菜单里的套件名单。

已有同类 C SDK 可在 `sdks` 下新增一行，例如 `- {name: extra, prefix: BB_X}`。对应的 `bb_binarys/bb_sdk_extra` 须提供同一约定的 `BB_X_Version` 和 `BB_X_Free`。模板变更后运行 `bash scripts/gen_pre_build_config.sh all`，一并提交有变化的生成文件。

这些声明限定打包和检查范围。新增业务接口、安装逻辑和运行先后关系仍由实际模块实现。GPU 是具体计算功能的运行条件。构建机只核对可离线验证的交付物，实际计算需要到目标环境另验。

## SDK

根目录 `build.sh` 调用 `bb_binarys/build_bb_binarys.sh` 构建 server 和 client 两份 C 归档（`.a` + `.h`），与 API 服务分包。本机 SDK 位于 `build/local/<mode>/bb_sdk_{server,client}/`。Linux `pack` 先按目标架构生成 `build/<mode>/bb_sdk_{server,client}/`，再由 `scripts/linux_release_pack.sh` 打包已有产物。

构建脚本通过 `go list` 读取目标 SDK 的 cgo 链接参数，将所需的 xjbBox 静态库对象合入归档。合并后若仍有未解析的 xjbBox 函数，构建失败。独立链接验收时，将每份 SDK 的 `.a` 和 `.h` 分别复制到空目录，只链接该归档和平台系统库。客户端和服务端分别用 `BB_C_Version`、`BB_S_Version` 读取版本号，用 `BB_C_BuildInfo(char **out)`、`BB_S_BuildInfo(char **out)` 读取各自的完整构建记录。成功返回 0，结果应与对应 SDK 的 `BUILD_INFO.txt` 逐字一致。每个返回值分别用所属库的 `BB_C_Free` 或 `BB_S_Free` 释放。

## 脚本与生成器

`scripts/` 包含 Linux 打包、运行环境准备、检查及发布辅助脚本。根目录提供 `build.sh`、`prepare_runtime.sh`、`gen_frontend.sh`、`gen_proto.sh`、`gen_test_ui.sh`、`gen_api_docs.sh` 和 `git_tag.sh`。

构建入口和运行环境入口各自独立。

```text
build.sh
├── bb_binarys/build_bb_binarys.sh         编译各 C SDK，检查归档符号
├── 本机构建                              编译主程序，归档本机 ZIP
└── pack → scripts/linux_release_pack.sh  编译 Linux 主程序，组装套件和 SDK 包

prepare_runtime.sh                       显式准备开发运行环境
└── scripts/suites/<套件>/                只处理所选套件
```

三个构建脚本共用 [build_common.sh](../../bb_build/build_common.sh) 的函数。加载该文件不会启动构建。程序名与版本取自 `bb_config/config.go`，提交和工作区状态由 Git 读取，`BB_BUILD_*` 只保存本次结果。主程序和 SDK 复用同一套 Linux 编译器选择规则。`scripts/repo_src_defaults.sh` 管理子模块源码和示例来源。

Linux 打包时，每个目标在独立子 shell 中加载临时配置，用完即清理。模式由本次命令选择。套件字段使用 `PRODUCT_<套件名>_*`，独立 SDK 使用 `SDK_NAMES`。同一工作区内的目标按顺序构建，共用 `build/<mode>/` 暂存目录。Actions 的两个架构各用自己的工作区。

- `.proto` 源在 `bb_api/bb_api_grpc/proto/`，生成的 `.pb.go` 在 `bb_api/bb_api_grpc/bb_protobuf/`，只由 `gen_proto.sh` 生成。
- `bb_docs/api_methods.md` 只由 `gen_api_docs.sh` 从方法注册表生成，禁止手改。
- `git_tag.sh` 打 tag 并发版。预构建配置里的版本必须与 `bb_config` 中的 `ProjectVersion` 一致。
- `scripts/gen_pre_build_config.sh all` 从 `bb_build/pre_build_config_template.yaml` 生成两份架构配置和[工具版本记录](#uv-和-python-版本)。变更上游版本见 [上游版本选择](#上游版本选择)。

## 发版工作流

发版入口是无参 `./git_tag.sh`。[Release 工作流](../../.github/workflows/release.yml) 在 `ubuntu-24.04`（amd64）与 `ubuntu-24.04-arm`（arm64）上并跑。`Build` 通过 `actions/setup-go` 读取根目录 `go.mod` 的 Go 版本。每台 runner 通过原生构建工具与版本检查后，按本机架构依次执行以下命令。

```bash
FORCE_PACK=1 bash ./build.sh pack release "linux_$TARGET_ARCH"
FORCE_PACK=1 bash ./build.sh pack test "linux_$TARGET_ARCH"
```

随后每台 runner 运行 `gen_release_assets.go check-upload`，核对两种模式的所有公开附件，逐包检查整合包与 C SDK。通过后由 `Upload to Assets` 一次上传 `./build/upload_tmp_dir/bioBox_*.zip`。原生构建检查与包名见 [原生双架构打包与发版](../bb_build/native_release.md)。

公开附件共 12 个 ZIP（API 整合包、SDK server、SDK client × release / test × 两个架构）。同目录的独立 `protenix_*`、`pxdesign_*` ZIP 不上传。没有总 `SHA256SUMS`，不经 Actions artifacts 中转，也不回拉二次上传。

两台 runner 都成功后，`RemoveOldRelease` 使用 [GitHub 托管镜像预装的 `gh`](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/use-github-cli)，由 `scripts/release_cleanup.sh` 按既定规则清理更早的旧版。
