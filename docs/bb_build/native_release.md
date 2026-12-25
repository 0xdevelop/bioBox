# 原生双架构打包与发版操作

发版入口是无参 `./git_tag.sh`。[Release 工作流](../../.github/workflows/release.yml) 使用 Linux `pack` 交付包。本机 `./build.sh`、`./build.sh all` 和 `./build.sh release` 都输出到 `build/local/release/`，这些产物不参与上传。命令用法见 [构建、打包与发版](../dev/build.md)。

## 原生矩阵与依赖边界

| matrix.arch | runs-on | 打包目标 |
| --- | --- | --- |
| amd64 | ubuntu-24.04 | linux_amd64，release 和 test |
| arm64 | ubuntu-24.04-arm | linux_arm64，release 和 test |

CI 使用 `go.mod` 指定的 Go 版本，构建工具包括 gcc/build-essential、pkg-config、zip/unzip 和 Bun。`scripts/check_native_build.sh` 核对 Linux 与机器架构、Go 宿主与目标、`CGO_ENABLED=1` 及 gcc 目标。这项检查针对构建机。`pack` 仅归档部署材料，不运行目标机的 `check_host_env.sh`，不准备套件环境。

工作流按发版提交的 gitlink 递归检出子模块，不调用 `scripts/update_upstreams.sh` 查询上游新版本。需要变更上游版本时，在发版前按 [上游版本选择](../dev/build.md#上游版本选择) 核对并提交实际改动。

## 打包、检查与上传

两个原生 runner 并行工作。每个 runner 独立完成以下步骤。

1. 校验原生构建环境和版本，从模板生成两份架构配置和[工具版本记录](../dev/build.md#uv-和-python-版本)。
2. 设置 `FORCE_PACK=1`，依次执行 `./build.sh pack release "linux_$TARGET_ARCH"` 和 `./build.sh pack test "linux_$TARGET_ARCH"`。
3. 用 `gen_release_assets.go check-upload` 对本架构的公开附件做[上传前检查](#上传前检查)。
4. 通过后，`Upload to Assets` 一次上传 `./build/upload_tmp_dir/bioBox_*.zip` 到 GitHub Release。

Linux `pack` 遇到子模块未检出或 HEAD 与 gitlink 不符时拒绝打包。已发布的 `v0.0.14` 不含以下 [示例交付调整](../dev/build.md#包内示例)。

- 整合包将主仓 `example_test/` 的自有材料放入 `example_datas/`，按锁定版本生成 `INDEX.md` 和 `files/`。
- 套件归档将同一份快照中的 `src/<app>/examples/`（如有）移到套件顶层 `examples/`，只保留一份。

每个架构的每种模式公开以下三类附件，`<version>` 取带 `v` 的项目版本号。

```text
bioBox_linux_<arch>_<mode>_<version>.zip
bioBox_sdk_server_linux_<arch>_<mode>_<version>.zip
bioBox_sdk_client_linux_<arch>_<mode>_<version>.zip
```

每个 runner 上传 6 个 ZIP，两个架构合计 12 个。独立 `protenix_*`、`pxdesign_*` ZIP 留在打包目录，不公开上传。工作流不上传总 `SHA256SUMS`，不经 Actions artifacts 中转，也不回拉附件二次上传。

## 上传前检查

在 Linux 原生构建机完成两种模式打包后，从仓库根目录运行同一条检查命令。

```bash
go run scripts/gen_release_assets.go check-upload --dir ./build/upload_tmp_dir --arch "$(go env GOHOSTARCH)" --commit "$(git rev-parse HEAD)"
```

检查只读待上传目录，临时文件放在仓库 `tmp/`。任一项失败即阻止当前 runner 上传。

- 以 [交付配置](../dev/build.md#交付归属与扩展) 推导公开文件名，对照 `bioBox_*.zip` 的实际匹配项。缺包、旧包混入、错误架构或符号链接都不通过。独立套件包不参与这次匹配。
- 每份 ZIP 核对 `BUILD_INFO.txt` 的项目、产品、版本、运行模式、系统、架构、完整提交和干净构建标记。
- 整合包根目录和每个套件的 `BUILD_INFO.txt` 都须记录 `uv_version` 与 `python_version`。两项必须与构建模板的精确版本一致，缺失、重复或不一致时停止上传。这两项检查只适用于带运行环境的包。
- 每个套件的 `dependency_lock_sha256` 必须与包内 `deps/<套件>.txt` 一致。上传前还将该文件和声明的补丁与仓库逐字节比对，按本次 gitlink 和目标架构复核[清单输入](../dev/build.md#套件依赖清单)。此检查不安装任何套件。
- 整合包核对主程序的 ELF 架构和 Go 构建信息中的完整提交及工作区状态，再运行包内程序的 `version` 命令复核版本、运行模式和提交短号。逐项核对套件清单、构建信息与补丁。套件的 `src/SRC_SHA` 必须与主仓该次提交的 gitlink 一致。`check-upload` 从 ZIP 直接读取 `bb_runtime_resource/installed.go` 已登记的随包源码，按安装后复核所用的同一份 SHA-256 逐项比对。缺失或内容变化即停止上传。仅在安装后出现的外部依赖仍在目标机复核。
- 每份 C SDK 从 ZIP 取出自己的 `.a` 和 `.h`，在独立临时目录用系统编译器链接最小 C 程序。程序调用对应的 `Version` 和 `Free`，核对返回版本。无须启动服务或连接外部 API。

## 上传前的整合包检查

`check-upload` 先对照构建配置核验整合包 `BUILD_INFO.txt` 的 `runtimes` 和每个 `check_set.<套件名>`，拒绝缺项、多项和集合不符。随后分别对 release 和 test 整合包调用 `scripts/check_bundle_resources.sh`。脚本解压到临时目录，确认安装脚本与仓库版本一致，核对包根及各套件内的 `check_host_env.sh`、`prepare_runtime_tools.sh` 与本次仓库脚本逐字节一致，复用安装脚本的清单检查函数，核对示例索引、文件和脚本权限，并确认包内未预置 `conf/config.yaml`。状态查询使用解压出的主程序，只检查清单中非空的资源集合，忽略宿主的 `BIOBOX_PREFIX` 和各套件的 `*_ENV_FILE`。

当前构建的整合包必须包含[主程序摘要](../dev/build.md#linux-打包)。检查脚本在执行包内程序前确认摘要存在且匹配。旧固定单元的安装兼容规则不适用于新包上传。

在新解压、缺少资源且默认关闭下载的条件下，对同一个集合核对两次输出。

| 检查 | 预期结果 |
| --- | --- |
| 普通 `status` 重定向到文件 | 退出码 `0`，JSON 中的集合 ID 匹配，`state` 为 `download_disabled`，`can_prepare` 为 `false`，`guidance` 和 `missing` 非空。`missing` 和 `missing_sources` 各自无重复，后者只能包含前者列出的文件。 |
| 安装报告使用的 `status … --summary` | 退出码 `3`，单行文本与 JSON 的 `message` 一致，缺项数等于 `missing` 的长度。存在缺来源项时，摘要列出的数量必须与 `missing_sources` 的长度相同。摘要不含路径、文件名或确认指纹。 |

检查日志按资源集合打印缺项和缺来源的数量。存在缺来源项时，Actions 发出警告，说明空目录下该集合无法整体下载。数量从本次包内程序的响应读取，不预设固定值。警告允许交付主程序，不能作为资源可用的证据。状态、摘要或脚本不一致时检查失败。

两次查询的标准错误都应为空。脚本还检查缺件及运行环境未安装时的拒绝路径。检查通过只覆盖包内材料、状态输出和这些拒绝路径。目标机安装、用户级服务和实际功能仍需分别验收。安装时各类提示见[如何看安装结果](../dev/install.md#如何看安装结果)。

## 本地检查

```bash
go run scripts/gen_release_assets.go self-test
bash scripts/check_native_build.sh arm64  # amd64 原生机器使用 amd64
bash -n git_tag.sh
bash -n scripts/linux_release_pack.sh
bash -n scripts/check_native_build.sh
```

`self-test` 包含静态检查、测试样例和隔离仓库中的无参 `git_tag.sh` 契约测试。它不在 Release 工作流中执行。判断发版结果需查看两台 runner 的实际运行与上传结果，目标机安装和业务验收另行核实。
