# 在线升级

用主程序命令手动升级或回退，不自动升级，也不在用户单元启动前联网。

```bash
bioBox update
bioBox update -y
bioBox rollback
bioBox rollback -y
bioBox rollback bioBox.bak_2026-12-11_13-00-00
```

这两条命令走 `bb_custom_cmd`，处理完就退出，不会拉起 API、存储或前端。纯 root 且没有有效普通用户 `SUDO_USER` 会直接拒绝。

配置在安装前缀 `conf/config.yaml`：

```yaml
update:
  auto: false
  update_type: "github-release"
  upstream_url: "https://github.com/0xdevelop/bioBox/releases/latest/download/bioBox_linux_{arch}_release_{version}.zip"
```

`auto` 只保留兼容，不再生效。`{arch}` 用本机架构替换，`{version}` 用 GitHub latest release 的标签替换，不把 tags 列表第一项当 latest。私有代码仓把 `upstream_url` 指到公开的 release 仓即可。

请直接执行目标安装目录中的 `bioBox`。在线升级与回退按该二进制所在目录匹配[用户单元](install.md#安装)，不会根据 `BIOBOX_PREFIX` 改选另一套。只允许一个单元的启动程序和工作目录匹配，且用户管理器必须载入同一文件。未找到、重复匹配、加载状态不一致或状态正在切换时停止。升级在下载结束后再次核对。维护期间锁定本套安装目录，避免和安装菜单或另一个命令同时写入。

普通用户不需要 sudo。若通过 sudo 执行且 `SUDO_USER` 为普通用户，会切回该用户并设置其 `XDG_RUNTIME_DIR` 再执行 `systemctl --user`。旧版二进制可能固定操作 `bioBox.service`，多套并存前请先用新版安装脚本菜单 2 更新旧程序。

下载后按 Release 资产的 SHA-256 校验，失败时不替换程序。包内只取文件名恰好等于 `bioBox` 的程序。若包内有 `bioBox.service`，写入用户级单元目录并把 `__APP_DIR__` 换成安装前缀。当前二进制先复制为 `bioBox.bak_<时间戳>`。配置缺 `update` 项时先备份再只补缺失项。同一次升级的配置、服务单元和程序备份使用相同后缀，同秒重名时追加毫秒值。

## 回退目标与失败恢复

| 操作 | 影响范围 |
|---|---|
| `bioBox rollback` | 选择当前目录下文件名时间戳最新的 `bioBox.bak_*`。有同后缀的配置备份时同步恢复，没有则保留现有配置。 |
| `bioBox rollback <备份文件名>` | 在本安装目录中显式选择 `bioBox.bak_*` 或 `bioBox.rollback_*`。只传文件名。 |
| [安装菜单 4](install.md#失败恢复与脚本清理) | 只回退已安装清单中的运行时。主程序、配置、用户单元保持原样。 |

主程序回退前保留 `bioBox.rollback_<Unix 毫秒>`。若本次要还原配置，同时保留同后缀的 `config.yaml.rollback_*`。保护副本不会被默认选中。目标二进制与当前文件相同时，命令直接结束，保留之后手工修改的配置，也不重启服务。要重新升级，可用 `bioBox update` 或在目标版本解压目录中选菜单 2。

升级和回退都保留原先的停服状态。原来运行的实例需要重启并读回 `ActiveState=active`。如果替换或重启失败，先恢复本次改过的文件，再恢复原服务状态。即使已成功恢复，命令仍返回失败。排除故障后可重试原命令。若提示恢复不完整，先核对保护副本、配置和目标用户单元，不要用重复回退代替排查。

主程序回退不切换 Protenix 或 PXDesign 运行时，也不回退单元模板。回到旧二进制后，下一条命令执行的是旧版维护逻辑。`v0.0.18` 及此前按同一命名规则生成的历史 `.bak_*` 无法仅凭文件名区分用途，拿不准时请明确指定已核实的备份。

## 流程

```mermaid
flowchart TD
  start([bioBox update]) --> rootCheck{纯 root 且无有效 SUDO_USER?}
  rootCheck -->|是| refuse[拒绝并退出]
  rootCheck -->|否| sudoUser{euid=0 且有普通 SUDO_USER?}
  sudoUser -->|是| reexec[runuser 切回该用户后重跑]
  sudoUser -->|否| identity[核对安装目录和用户单元]
  reexec --> identity
  identity --> loadCfg[读 conf/config.yaml 的 update]
  loadCfg --> query[查 GitHub releases/latest]
  query --> same{已是 latest?}
  same -->|是| noop[什么都不做]
  same -->|否| confirm{已 -y 或终端确认 yes?}
  confirm -->|否: 无终端且无 -y| exitNoTTY[退出]
  confirm -->|否: 回答非 yes| cancel[取消]
  confirm -->|是| dl[下载 zip 并显示进度]
  dl --> verify{sha256 校验}
  verify -->|失败| leave[安装目录不动并退出]
  verify -->|通过| extract[解出同名二进制到缓存]
  extract --> recheck[复核单元归属和模板]
  recheck --> bakBin[当前二进制备份为 bak_时间戳]
  bakBin --> cfgMiss{配置缺 update 项?}
  cfgMiss -->|是| bakCfg[备份 config.yaml 后只补缺失项]
  cfgMiss -->|否| unit
  bakCfg --> unit[可选更新用户级 unit]
  unit --> replace[替换安装目录二进制]
  replace -->|失败| restore1[保留原程序并恢复配置与单元]
  replace -->|成功| restart[重载用户单元，仅重启原先运行的服务并核对状态]
  restart -->|失败| restore2[恢复二进制、配置与单元后恢复原服务状态]
  restart -->|成功| done([完成])
```

```mermaid
flowchart TD
  start([bioBox rollback]) --> rootCheck{纯 root 且无有效 SUDO_USER?}
  rootCheck -->|是| refuse[拒绝并退出]
  rootCheck -->|否| pick[锁定本安装目录，指定备份名或取最新升级备份]
  pick --> same{目标与当前二进制相同?}
  same -->|是| skip[保留配置和服务状态]
  same -->|否| confirm{已 -y 或终端确认 yes?}
  confirm -->|否| cancel[退出]
  confirm -->|是| identity[核对安装目录和用户单元]
  identity --> safety[单独保留操作前的程序副本]
  safety --> cfgRestore{存在同戳 config 备份?}
  cfgRestore -->|是| bakCfg[先备份当前配置再还原]
  cfgRestore -->|否| repl
  bakCfg --> repl[用备份替换二进制]
  repl -->|失败| keep[保留原程序并恢复本次改过的配置]
  repl -->|成功| restart[仅重启原本运行的单元并核对状态]
  restart -->|失败| undo[恢复程序和配置后恢复原服务状态]
  restart -->|成功| done([完成])
```
