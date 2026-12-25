# Protenix 命令行工具

在一台装了 NVIDIA GPU（如 GB10 / aarch64）的机器上，从结构输入做蛋白结构预测。本包是命令行工具，不是常驻服务。

> 本单产品包由 Linux `pack` 生成，不单独上传到公开 Release。独立模式仍有下文所述的协调器依赖。公开的 API 整合包 `bioBox_linux_<arch>_release_v*.zip` 在 `runtime/protenix/` 下包含本包内容，由普通用户通过 `install_bioBox.sh` 装到 `$INSTALL_HOME/.bioBox/runtime/protenix`（可用 `BIOBOX_PREFIX` 覆盖），与本包的独立安装目录互不影响。

## 前置条件

- NVIDIA 驱动与 CUDA 13 工具链（有 `nvidia-smi`、`nvcc`，默认 `CUDA_HOME=/usr/local/cuda-13.0`）
- [uv](https://github.com/astral-sh/uv) 与 Python 3.14 属于用户工具，交付安装流程可按需补齐
- 安装软件依赖需要网络。版本和文件摘要见包内 `deps/protenix.txt`，清单摘要见 `BUILD_INFO.txt`。若提示清单缺失、摘要或架构不符，请核对下载包并重新完整解压。模型资源另行管理，默认关闭自动下载。
- 不需要 sudo、Docker、conda

## 安装

包内 `scripts/check_host_env.sh` 无参数或传 `check` 时只读检查并输出脱敏结果，拒绝旧参数 `install`。缺少系统级依赖时停止安装，包括用户工具。对外入口仍为 `install_protenix.sh`。`scripts/prepare_runtime_protenix.sh` 和 `scripts/prepare_runtime_tools.sh` 由安装流程内部调用。

若出现 `uv uvx` 同名命令提示，可从安装日志核对本套 `uv` 和 Python 的版本及绝对路径。无需改全局 `PATH`。更新保留 `conf/protenix.env`，请按模板填写字面量，带空格的值要加引号。配置不能执行命令或改写工具路径。

```bash
unzip protenix_linux_arm64_release_v*.zip
cd protenix
./install_protenix.sh install
```

默认装到 `~/.local/share/protenix`。换目录：`PROTENIX_PREFIX=/your/dir ./install_protenix.sh install`。
既有机器上的权重不再通过已退役环境变量复制；在整合包部署中请改 `runtime/protenix/conf/protenix.env` 的数据根路径（或使用既有目录软链接）并由 `bioBox resource prepare` 校验就位。

安装完成后命令入口是 `~/.local/share/protenix/bin/protenix-run`。

> **独立模式尚未验收。** 单产品包未附带资源协调器。安装只准备运行环境，执行时仍要通过资源协调器的检查。`protenix-run` 对不支持的子命令或选项返回 `4`。公开交付使用整合包 `bioBox_linux_<arch>_release_v*.zip`。

## 跑一次预测

```bash
RUN=~/.local/share/protenix/bin/protenix-run
mkdir -p ~/px_job
cp examples/input.json ~/px_job/input.json
"$RUN" pred -i ~/px_job/input.json -o ~/px_job/output --use_msa false -s 101
```

整合包（或提供相邻 `bioBox` 协调器并完成资源就绪后）的成功判断：命令退出码为 0、`~/px_job/output/` 下有 `.cif` 文件、没有 `output/ERR/` 目录、运行时 `nvidia-smi` 看得到 GPU 占用。
（上游在个别样本出错时自身仍返回 0 并只写 `ERR/`；`protenix-run` 检测到 `ERR/` 会改为返回 3。）

## 切换模型

模型在 `~/.local/share/protenix/conf/protenix.env` 里的 `PROTENIX_MODEL`，默认 `protenix_base_default_v1.0.0`（公开权重）。
改成 `protenix-v2` 需要自备授权权重，放到 `conf` 里 `PROTENIX_ROOT_DIR` 指向的 `checkpoint/protenix-v2.pt`；没有就会直接报错，不会去下载。
也可一次性覆盖：`"$RUN" pred -n <模型名> -i ... -o ...`。

## 升级 / 回退 / 卸载 / 查看状态

```bash
# 升级：在新版本的解压目录里执行（配置和权重都保留；失败不影响当前版本）
./install_protenix.sh update
# 只读检查上一版本能否回退
./install_protenix.sh status --previous
# 回到上次升级前的版本。成功后重复执行保持当前版本，再次升级才会产生新目标。
./install_protenix.sh rollback
# 查看状态（版本、提交、模型、是否可运行）
./install_protenix.sh status
# 卸载（保留配置和权重）
./install_protenix.sh uninstall
# 连配置和权重一起删
./install_protenix.sh uninstall --purge
```

## 常见问题

| 现象 | 处理 |
|------|------|
| 找不到 uv 或 Python 3.14 | 先核对系统级依赖，系统项满足后由安装流程处理用户工具 |
| 找不到 nvcc | 装 CUDA 13 工具链，或把 `CUDA_HOME` 指对 |
| 退出码 0 但只有 `ERR/`、没有 CIF | 按失败样本排查输入；别只看退出码 |
| GPU 利用率一直 0 | 查驱动、`nvidia-smi`、`torch.cuda.is_available()` |
| 切 `protenix-v2` 报缺权重 | 放入授权权重，或改回 v1 |
