# 原生双架构打包与发版操作

发版入口是无参 `./git_tag.sh`。[Release 工作流](../../.github/workflows/release.yml) 使用 Linux `pack` 交付包。本机 `./build.sh`、`./build.sh all` 和 `./build.sh release` 都输出到 `build/local/release/`，这些产物不参与上传。命令用法见 [构建、打包与发版](../dev/build.md)。

## 原生矩阵与依赖边界

| matrix.arch | runs-on | 打包目标 |
| --- | --- | --- |
| amd64 | ubuntu-24.04 | linux_amd64，release 和 test |
| arm64 | ubuntu-24.04-arm | linux_arm64，release 和 test |

CI 使用 `go.mod` 指定的 Go 版本，构建工具包括 gcc/build-essential、pkg-config、zip/unzip 和 Bun。`scripts/check_native_build.sh` 核对 Linux 与机器架构、Go 宿主与目标、`CGO_ENABLED=1` 及 gcc 目标。这项检查针对构建机。`pack` 仅归档部署材料，不运行目标机的 `check_host_env.sh`，不准备套件环境。

## 打包、检查与上传

两个原生 runner 并行工作。每个 runner 独立完成以下步骤。

1. 校验原生构建环境和版本，生成预构建配置。
2. 设置 `FORCE_PACK=1`，依次执行 `./build.sh pack release "linux_$TARGET_ARCH"` 和 `./build.sh pack test "linux_$TARGET_ARCH"`。
3. 用 `scripts/check_bundle_resources.sh` 检查实际产出的 `build/upload_tmp_dir/bioBox_linux_<arch>_release_<version>.zip`。这一项只检查 release 整合包。
4. 通过后，`Upload to Assets` 一次上传 `./build/upload_tmp_dir/bioBox_*.zip` 到 GitHub Release。

每个架构的每种模式公开以下三类附件，`<version>` 取带 `v` 的项目版本号。

```text
bioBox_linux_<arch>_<mode>_<version>.zip
bioBox_sdk_server_linux_<arch>_<mode>_<version>.zip
bioBox_sdk_client_linux_<arch>_<mode>_<version>.zip
```

每个 runner 上传 6 个 ZIP，两个架构合计 12 个。独立 `protenix_*`、`pxdesign_*` ZIP 留在打包目录，不公开上传。工作流不上传总 `SHA256SUMS`，不经 Actions artifacts 中转，也不回拉附件二次上传。

## 本地检查

```bash
go run scripts/gen_release_assets.go self-test
bash scripts/check_native_build.sh arm64  # amd64 原生机器使用 amd64
bash -n git_tag.sh
bash -n scripts/linux_release_pack.sh
bash -n scripts/check_native_build.sh
```

`self-test` 包含静态检查、测试样例和隔离仓库中的无参 `git_tag.sh` 契约测试。它不在 Release 工作流中执行。判断发版结果需查看两台 runner 的实际运行与上传结果，目标机安装和业务验收另行核实。
