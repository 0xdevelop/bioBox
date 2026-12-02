# 构建、打包与发版

验收记录和公开交付物说明仍在 [docs/bb_build](../bb_build/)，本页只写仓库内怎么构建和上传。

## 入口

根目录 `build.sh` 是总入口。无参数或 `release` / `test` / `debug` 时，按本机编译主包（不设 `GOOS=linux`）。`bash ./build.sh` 默认打本机 release 包，`bash ./build.sh test` 打 test 包。用法见 `bash ./build.sh --help`。

阶段命令：

- `bash ./build.sh pack [release|test|debug] [linux_amd64|linux_arm64|both|*.yaml]`
- `bash ./build.sh protenix` / `bash ./build.sh pxdesign`
- `bash ./build.sh all …`

## SDK

`bb_binarys/build_bb_binarys.sh` 只构建 SDK（server / client）的无系统依赖 C 归档（`.a` + `.h`），产物写到 `build/<mode>/bb_sdk_{server,client}/`，不进入 API 服务程序目录。只允许由仓库根 `build.sh` 调用（也可在 `bb_binarys/` 直接执行调试）。`pack` 先按 arch 构建 SDK，再交给 `scripts/linux_release_pack.sh` 打包已有产物；打包脚本不得直接调用 `bb_binarys`。

## 脚本与生成器

`scripts/` 只留本仓的 Linux 打包、前缀安装和检查，以及 `gen_pre_build_config`、`gen_release_assets.go`。根目录还保留 `gen_frontend.sh`、`gen_proto.sh`、`gen_test_ui.sh`、`gen_api_docs.sh`、`git_tag.sh`。

- `.proto` 源在 `bb_api/bb_api_grpc/proto/`，生成的 `.pb.go` 在 `bb_api/bb_api_grpc/bb_protobuf/`，只由 `gen_proto.sh` 生成。
- `bb_docs/api_methods.md` 只由 `gen_api_docs.sh` 从方法注册表生成，禁止手改。
- `git_tag.sh` 打 tag 并发版。预构建配置里的版本必须与 `bb_config` 中的 `ProjectVersion` 一致。
- `scripts/gen_pre_build_config.sh` 从 `bb_build/pre_build_config_template.yaml` 固化 `bb_build/gen_pre_build_config_linux_{amd64,arm64}.yaml`。固化文件可手改后用工具 `-validate` 校验。生成器不写文件头注释。

## 发版工作流

`.github/workflows/release.yml` 在 amd64 与 arm64 两台 runner 上并跑。每个平台执行 `bash ./build.sh` 再 `bash ./build.sh test`，然后一步把 `./build/upload_tmp_dir/*` 传到同一 GitHub Release。两边文件名按平台区分，各传各的，不经 Actions artifacts 中转，也不再汇总后再传一份总校验文件。

清理规则由 `scripts/release_cleanup.sh` 执行：发新版时按既定规则收更早的旧版，不改已经发出的当前版。
