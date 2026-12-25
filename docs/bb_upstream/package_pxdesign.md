# PXDesign 命令行工具

在一台装了 NVIDIA GPU（如 GB10 / aarch64）的机器上，对给定靶点做蛋白 binder 设计。本包是命令行工具，不是常驻服务。

> 本单产品包由 Linux `pack` 生成，不单独上传到公开 Release。独立模式仍有下文所述的协调器依赖。公开的 API 整合包 `bioBox_linux_<arch>_release_v*.zip` 在 `runtime/pxdesign/` 下包含本包内容，由普通用户通过 `install_bioBox.sh` 装到 `$INSTALL_HOME/.bioBox/runtime/pxdesign`（可用 `BIOBOX_PREFIX` 覆盖），与本包的独立安装目录互不影响。

## 前置条件

- NVIDIA 驱动与 CUDA 13 工具链（有 `nvidia-smi`、`nvcc`，默认 `CUDA_HOME=/usr/local/cuda-13.0`）
- [uv](https://github.com/astral-sh/uv) 与 Python 3.14 属于用户工具，交付安装流程可按需补齐
- 安装软件依赖需要网络。版本、文件摘要和 Git 来源见包内 `deps/pxdesign.txt`，清单摘要见 `BUILD_INFO.txt`。若提示清单缺失、摘要或架构不符，请核对下载包并重新完整解压。模型资源另行管理，默认关闭自动下载。
- 不需要 sudo、Docker、conda

## 安装

包内 `scripts/check_host_env.sh` 无参数或传 `check` 时只读检查并输出脱敏结果，拒绝旧参数 `install`。缺少系统级依赖时停止安装，包括用户工具。对外入口仍为 `install_pxdesign.sh`。`scripts/prepare_runtime_pxdesign.sh` 和 `scripts/prepare_runtime_tools.sh` 由安装流程内部调用。

若出现 `uv uvx` 同名命令提示，可从安装日志核对本套 `uv` 和 Python 的版本及绝对路径。无需改全局 `PATH`。更新保留 `conf/pxdesign.env`，请按模板填写字面量，带空格的值要加引号。配置不能执行命令或改写工具路径。

```bash
unzip pxdesign_linux_arm64_release_v*.zip
cd pxdesign
./install_pxdesign.sh install
```

默认装到 `~/.local/share/pxdesign`。换目录：`PXDESIGN_PREFIX=/your/dir ./install_pxdesign.sh install`。
既有机器上的权重不再通过已退役环境变量复制；在整合包部署中请改 `runtime/pxdesign/conf/pxdesign.env` 的数据根路径（或使用既有目录软链接）并由 `bioBox resource prepare` 校验就位。

命令入口是 `~/.local/share/pxdesign/bin/pxdesign-run`。

> **独立模式尚未验收。** 单产品包未附带资源协调器。安装只准备运行环境，执行时仍要通过资源协调器的检查。`pxdesign-run` 对不支持的子命令或选项返回 `4`。公开交付使用整合包 `bioBox_linux_<arch>_release_v*.zip`。

## 跑一次设计

```bash
RUN=~/.local/share/pxdesign/bin/pxdesign-run
mkdir -p ~/pxd_job
cp -a examples ~/pxd_job/examples
cd ~/pxd_job
"$RUN" pipeline --preset preview -i ./examples/PDL1_quick_start.yaml -o ./out --N_sample 2
```

`pxdesign-run` 会自动补上权重目录、`--use_fast_ln False`、`--num_workers 0`。
整合包（或提供相邻 `bioBox` 协调器并完成资源就绪后）的成功判断：退出码 0、`out/` 下有 `.cif`、没有 `out/ERR/`、运行时 GPU 有占用。

## 升级 / 回退 / 卸载 / 查看状态

```bash
./install_pxdesign.sh update            # 在新版本解压目录里执行；配置和权重保留，失败不影响当前版本
./install_pxdesign.sh status --previous # 只读检查上一版本能否回退
./install_pxdesign.sh rollback          # 回到上次升级前的版本。成功后重复执行保持当前版本，再次升级才会产生新目标。
./install_pxdesign.sh status            # 版本、提交、是否可运行
./install_pxdesign.sh uninstall         # 卸载，保留配置和权重
./install_pxdesign.sh uninstall --purge # 连配置和权重一起删
```

## 常见问题

| 现象 | 处理 |
|------|------|
| 找不到 uv 或 Python 3.14 | 先核对系统级依赖，系统项满足后由安装流程处理用户工具 |
| 找不到 nvcc | 装 CUDA 13 工具链，或把 `CUDA_HOME` 指对 |
| 退出码 0 但只有 `ERR/`、没有 CIF | 按失败任务排查输入 |
| GPU 利用率一直 0 | 查驱动、`nvidia-smi`、`torch.cuda.is_available()` |
| layernorm / AF2 相关报错 | 入口默认已带 `--use_fast_ln False --num_workers 0`；确认没被手动覆盖 |
