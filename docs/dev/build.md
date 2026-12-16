# 构建、打包与发版

本页说明当前源码的构建与上传。运行模式和配置见 [调试手册](debug.md)，交付包的使用见 [安装规则](install.md)。[历史验收记录](../bb_build/) 只对应当时的版本。

**版本区别**　已发布的 `v0.0.14` 仍使用旧脚本，`build.sh all` 会执行 Linux 打包和环境安装。下文的 `all` 语义、本机输出目录和独立开发准备入口适用于当前源码。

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

`build/local/<mode>/` 下有主程序目录 `bioBox/`、两个 SDK 目录 `bb_sdk_server/` 和 `bb_sdk_client/`，以及分别生成的三个 ZIP。主程序包只收录 `example_test/` 下由 Git 跟踪的文件。即使在 Linux 上，本机 ZIP 也不含 Linux 安装脚本、systemd 单元、`runtime/` 或 `check_host_env.sh`。

本机 `test` 模式在编译前执行 `go run scripts/gen_release_assets.go self-test`，检查发版约定。Linux `pack test` 不执行这项自检。

不经过 `build.sh` 时先跑 `./gen_test_ui.sh && ./gen_frontend.sh`（`dist/` 不进仓，缺产物时 `go build` 会失败），再 `go build -o bioBox .`。本地起服务的配置与端口见 [调试手册](debug.md)。

### Linux 打包

`./build.sh pack [release|test|debug] [linux_amd64|linux_arm64|both|*.yaml]` 生成 Linux 交付包。省略模式时用 `release`，省略目标时打两个架构。使用 `.yaml` 或 `.yml` 参数时，根脚本从路径中的 `linux_amd64` 或 `linux_arm64` 识别目标，按架构选择固化配置。

旧写法 `all [mode] <目标>` 仅在显式给出平台目标时按 `pack` 处理，例如 `./build.sh all test linux_arm64` 等同 `./build.sh pack test linux_arm64`。

```bash
git submodule update --init --recursive
./build.sh pack release linux_arm64
```

`pack` 在 `build/<mode>/` 组装各包，将 ZIP 写入 `build/upload_tmp_dir/`。每次 `pack` 都调用构建工具并重新生成 ZIP。Actions 仍传 `FORCE_PACK=1`，本地无需额外设置。整合包保留安装脚本、用户级 systemd 单元、`runtime/`、宿主检测脚本和 `example_test/`。打包只收集安装材料，目标机上的安装与验收另行进行。

交叉编译 Linux 包时，默认编译器为 `x86_64-linux-gnu-gcc` / `aarch64-linux-gnu-gcc`，可用 `CC_linux_amd64` / `CC_linux_arm64` 指定。`tmp/`、`build/`、`bb_prefix/`、前端 `dist/` 和 `node_modules/` 都是可再生成产物，不进 git。

### 开发环境准备

仓库根目录的 `./prepare_runtime.sh <suite>` 只准备开发环境，不构建程序、不安装服务、不下载模型资源。必须显式选择 `protenix`、`pxdesign` 或 `all`。这里的 `all` 表示准备两套开发环境。省略选择会报错退出。`build.sh` 的旧单套件子命令 `protenix` 和 `pxdesign` 会报错并提示迁移到新入口。

只检查宿主时用 `./scripts/check_host_env.sh` 或 `./scripts/check_host_env.sh check`。两者都只读并输出脱敏结果，旧参数 `install` 会被拒绝。缺少系统级依赖时停止所有安装，包括用户工具。显式准备与交付安装共用内部脚本 `scripts/prepare_runtime_tools.sh`，系统项满足后才按需补齐用户工具。脚本分工见 [计算套件](suites.md#安装脚本)。

## SDK

根目录 `build.sh` 调用 `bb_binarys/build_bb_binarys.sh` 构建 server 和 client 两份 C 归档（`.a` + `.h`），与 API 服务分包。本机 SDK 位于 `build/local/<mode>/bb_sdk_{server,client}/`。Linux `pack` 先按目标架构生成 `build/<mode>/bb_sdk_{server,client}/`，再由 `scripts/linux_release_pack.sh` 打包已有产物。

## 脚本与生成器

`scripts/` 包含 Linux 打包、运行环境准备、检查及发布辅助脚本。根目录提供 `build.sh`、`prepare_runtime.sh`、`gen_frontend.sh`、`gen_proto.sh`、`gen_test_ui.sh`、`gen_api_docs.sh` 和 `git_tag.sh`。

- `.proto` 源在 `bb_api/bb_api_grpc/proto/`，生成的 `.pb.go` 在 `bb_api/bb_api_grpc/bb_protobuf/`，只由 `gen_proto.sh` 生成。
- `bb_docs/api_methods.md` 只由 `gen_api_docs.sh` 从方法注册表生成，禁止手改。
- `git_tag.sh` 打 tag 并发版。预构建配置里的版本必须与 `bb_config` 中的 `ProjectVersion` 一致。
- `scripts/gen_pre_build_config.sh` 从 `bb_build/pre_build_config_template.yaml` 固化 `bb_build/gen_pre_build_config_linux_{amd64,arm64}.yaml`。固化文件可手改后用工具 `-validate` 校验。生成器不写文件头注释。

## 发版工作流

发版入口是无参 `./git_tag.sh`。[Release 工作流](../../.github/workflows/release.yml) 在 `ubuntu-24.04`（amd64）与 `ubuntu-24.04-arm`（arm64）上并跑。每台 runner 通过原生构建工具与版本检查后，按本机架构依次执行以下命令。

```bash
FORCE_PACK=1 bash ./build.sh pack release "linux_$TARGET_ARCH"
FORCE_PACK=1 bash ./build.sh pack test "linux_$TARGET_ARCH"
```

随后每台 runner 用 `scripts/check_bundle_resources.sh` 检查本次打出的 release 整合包。通过后由 `Upload to Assets` 一次上传 `./build/upload_tmp_dir/bioBox_*.zip`。原生构建检查与包名见 [原生双架构打包与发版](../bb_build/native_release.md)。

公开附件共 12 个 ZIP（API 整合包、SDK server、SDK client × release / test × 两个架构）。同目录的独立 `protenix_*`、`pxdesign_*` ZIP 不上传。没有总 `SHA256SUMS`，不经 Actions artifacts 中转，也不回拉二次上传。

`scripts/release_cleanup.sh` 负责按既定规则清理更早的旧版。
