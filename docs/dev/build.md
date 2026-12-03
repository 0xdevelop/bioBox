# 构建、打包与发版

验收记录留在 [docs/bb_build](../bb_build/)，不当作现行发版说明。本页写仓库内怎么构建和上传。本地调试见 [调试手册](debug.md)。

## 入口

根目录 `build.sh` 是总入口。无参数或 `release` / `test` / `debug` 时，按本机编译主包（不设 `GOOS=linux`），不打 Linux 双架构包，也不安装 CUDA 前缀。SQLite 沿用本机 CGO，脚本不把 `CGO_ENABLED` 设成 0。`bash ./build.sh` 默认打本机 release 包，`bash ./build.sh test` 打本机 test 包。用法见 `bash ./build.sh --help`。

```bash
git submodule update --init --recursive
bash ./build.sh --help
bash ./build.sh                 # 本机 release
bash ./build.sh test            # 本机 test
bash ./build.sh debug           # 本机 debug
FORCE_PACK=1 bash ./build.sh pack release linux_arm64
```

不经过 `build.sh` 时先跑 `./gen_test_ui.sh && ./gen_frontend.sh`（`dist/` 不进仓，缺产物时 `go build` 会失败），再 `go build -o bioBox .`。本地起服务的配置与端口见 [调试手册](debug.md)。

阶段命令：

- `bash ./build.sh pack [release|test|debug] [linux_amd64|linux_arm64|both|*.yaml]`
- `bash ./build.sh protenix` / `bash ./build.sh pxdesign`
- `bash ./build.sh all …`

`pack` 只打发布包（不跑 GPU/pip）。`protenix` / `pxdesign` 只在仓库内 `bb_prefix/` 装开发用运行时（uv + Python 3.14 + torch cu130），不是正式安装。`all` 先打包再装两个 prefix。已就绪的步骤会跳过；`FORCE_PACK=1` / `FORCE_PROTENIX=1` / `FORCE_PXDESIGN=1` 强制重做。成功打包不等于目标机器已完成依赖安装或 GPU 推理。

需要 Go（`go.mod` 指定版本）、bun（现场构建前端与 test_ui）；打 zip 时还要 zip。打非本机 Linux arch 时交叉编译器默认 `x86_64-linux-gnu-gcc` / `aarch64-linux-gnu-gcc`，可用 `CC_linux_amd64` / `CC_linux_arm64` 指定。`tmp/`、`build/`、`bb_prefix/`、前端 `dist/` 和 `node_modules/` 都是可再生成产物，不进 git。

## SDK

`bb_binarys/build_bb_binarys.sh` 只构建 SDK（server / client）的无系统依赖 C 归档（`.a` + `.h`），产物写到 `build/<mode>/bb_sdk_{server,client}/`，不进入 API 服务程序目录。只允许由仓库根 `build.sh` 调用（也可在 `bb_binarys/` 直接执行调试）。`pack` 先按 arch 构建 SDK，再交给 `scripts/linux_release_pack.sh` 打包已有产物；打包脚本不得直接调用 `bb_binarys`。

## 脚本与生成器

`scripts/` 只留本仓的 Linux 打包、前缀安装和检查，以及 `gen_pre_build_config`、`gen_release_assets.go`。根目录还保留 `gen_frontend.sh`、`gen_proto.sh`、`gen_test_ui.sh`、`gen_api_docs.sh`、`git_tag.sh`。

- `.proto` 源在 `bb_api/bb_api_grpc/proto/`，生成的 `.pb.go` 在 `bb_api/bb_api_grpc/bb_protobuf/`，只由 `gen_proto.sh` 生成。
- `bb_docs/api_methods.md` 只由 `gen_api_docs.sh` 从方法注册表生成，禁止手改。
- `git_tag.sh` 打 tag 并发版。预构建配置里的版本必须与 `bb_config` 中的 `ProjectVersion` 一致。
- `scripts/gen_pre_build_config.sh` 从 `bb_build/pre_build_config_template.yaml` 固化 `bb_build/gen_pre_build_config_linux_{amd64,arm64}.yaml`。固化文件可手改后用工具 `-validate` 校验。生成器不写文件头注释。

## 发版工作流

发版入口是无参 `./git_tag.sh`。`.github/workflows/release.yml` 在 `ubuntu-24.04`（amd64）与 `ubuntu-24.04-arm`（arm64）上并跑。每台机执行：

```bash
FORCE_PACK=1 bash ./build.sh pack release linux_<arch>
FORCE_PACK=1 bash ./build.sh pack test linux_<arch>
```

本机入口仍是 `bash ./build.sh` 与 `bash ./build.sh test`。正式发版在原生分 arch 的 runner 上用上面的 `pack` 等价命令，不要把本机无参入口理解成已经按双 arch 打正式包。

步骤名 `Upload to Assets` 的实际上传路径是 `./build/upload_tmp_dir/bioBox_*.zip`。不要写成上传 `upload_tmp_dir/*`：同一次 pack 目录里还有独立的 `protenix_*`、`pxdesign_*` zip，那些不是公开 Release 附件；也不要上传会撞名的总校验文件。现行公开附件是 12 个 bioBox zip（API 整合包 + SDK server + SDK client，各 release/test，双 arch），没有总 `SHA256SUMS`，也不经 Actions artifacts 中转、不再回拉二次上传。

清理规则由 `scripts/release_cleanup.sh` 执行：发新版时按既定规则收更早的旧版，不改已经发出的当前版。
