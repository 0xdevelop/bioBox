# 安装规则

用户可见的安装方式见根目录 [README.md](../../README.md)。本页补整合包脚本 `example_files/install_bioBox.sh` 的实现约束。独立单产品安装见 [计算套件](suites.md)。

## 前缀与身份

- 默认前缀是该普通用户家目录下的 `.bioBox`（`$INSTALL_HOME/.bioBox`），可用 `BIOBOX_PREFIX` 覆盖。不再默认装到 `~/.local/share/bioBox`。
- 家目录以 `getent passwd` 为准，取不到再回退 `~用户名`，不用 `$HOME`（sudo 下常变成 `/root`）。
- 不自动创建专用用户。本人执行用当前用户；经 sudo 时取 `SUDO_USER`。纯 root 登录且没有有效 `SUDO_USER` 时直接拒绝。
- 进程、文件属主、Protenix/PXDesign 的 Python/uv/venv、`systemctl --user` 始终以该普通用户运行，不以 root 跑。
- sudo 只用于这次明确授权的事项（如 `enable-linger`），不把安装目录、配置、用户单元、runtime、Python/uv/venv 写到 `/root` 或 `/etc/systemd/system`。

## 用户单元与开机自启

- 默认只写用户级 systemd 单元，用 `systemctl --user`。单元里的 `ExecStart` / `WorkingDirectory` 在安装时写成已解析的绝对路径，不写 `User=`。
- 未授权 linger 时，用户级单元只在该用户登录后启动，会话结束会停。
- 开机未登录自启需要一次明确授权：`sudo loginctl enable-linger <普通用户>`。仅当本脚本以 sudo（带 `SUDO_USER`）执行「安装」时才启用 linger；脚本不会在没有授权时偷偷 sudo。
- 升级不需要 root，只用 `systemctl --user` 重启，也不改 lingering。
- 卸程序、数据和用户单元不需要 root。只有要撤掉开机自启（`disable-linger`）时才再要一次明确授权。卸载时若未授权撤 linger，不得把「留下 linger、单元已删」说成开机自启已完全清除。

## 配置

- 不把 `config_example.yaml` 拷进安装目录，也不覆盖已有 `conf/config.yaml` 或 `runtime/<app>.env`。
- 首次安装若还没有 `conf/config.yaml`，留给程序启动时生成。
- `update` 按发布包内 `UPDATE_LIST.txt` 只更新必要文件，不动 `conf/config.yaml`。自动更新项与需手动处理的配置见打包时生成的 `UPDATE_NOTES.txt`。
