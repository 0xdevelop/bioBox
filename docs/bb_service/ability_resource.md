[← 返回 README](../../README.md)

<!-- TOC -->

- [1. Resource 域定位与边界](#1-resource-域定位与边界)
- [2. 业务流转](#2-业务流转)
- [3. 方法契约](#3-方法契约)
    - [3.1. resource.availability](#31-resourceavailability)
    - [3.2. resource.sets](#32-resourcesets)
    - [3.3. resource.status](#33-resourcestatus)
    - [3.4. resource.prepare](#34-resourceprepare)
- [4. 数据与并发纪律](#4-数据与并发纪律)
- [5. 验收边界](#5-验收边界)
- [6. 实现进度](#6-实现进度)

<!-- /TOC -->

# 1. Resource 域定位与边界

用户服务可以在缺少套件资源时运行。普通成员和外部客户端可检查哪些功能可以提交。管理员负责核对配置与本机文件。服务、运行环境和资源分别报告，安装规则见[安装手册](../dev/install.md)。

# 2. 业务流转

```mermaid
flowchart TD
    Start[服务启动一次或用户查看状态] --> Check[按套件检查命令和配置清单]
    Submit[直接提交或组合提交] --> Check
    Check --> Log[首次或状态变化时记录日志]
    Check -->|查询| Status[返回摘要]
    Check -->|提交| Gate{所选套件就绪？}
    Gate -->|否| Stop[返回 10002，不写任务]
    Gate -->|是| Task[写入任务，执行前再次校验]
    Admin[管理员查看缺项和本地分片] --> Confirm{允许准备且确认当前清单？}
    Confirm -->|否| Skip[不创建准备任务]
    Confirm -->|是| Prepare[受理准备任务，执行前复核权限和清单]
```

# 3. 方法契约

JSON-RPC、MCP、WebSocket 和 gRPC 共用 `tools/call` 与下列方法。外部客户端以 `resource.availability` 判断可用性，查询成功时即使某个套件暂不可用，`CallToolResult.isError` 仍为 `false`。下列 JSON 是 `arguments`，完整入参见[注册表生成的清单](../../bb_docs/api_methods.md)。

## 3.1. resource.availability

按统一准入规则读取当前实例的套件摘要。

```json
{}
```

`sets` 按 `set` 区分套件及版本。当前业务表单分别使用 `protenix.v1` 和 `pxdesign.preview`。单独配置的 v2 另行检查。只有 `runtime_state` 和 `resource_state` 都为 `ready` 时，`available` 才为真。客户端读取结构化字段判断原因，`message` 只用于展示。响应不含本机路径、文件名、确认指纹或原始错误。

- `missing_count` 是本次检查的缺项总数，`missing_source_count` 是其中缺少有效来源的项数。两者均为十进制字符串，无法计数时省略。字段缺失不能当作零。
- 例如 `resource_state="download_disabled"`、`missing_count="3"`、`missing_source_count="1"` 表示下载策略已关闭，三项缺失中还有一项来源不完整。任一缺项缺少有效来源都会阻止整组下载。
- 资源检查通过后仍要看 `runtime_state`。查询结果只反映当时状态，实际提交会重新检查。

## 3.2. resource.sets

管理员列出已启用且能解析的集合 ID。列出集合只表示已配置。

```json
{}
```

## 3.3. resource.status

管理员查看指定集合的文件状态和最近记录的传输进度。原始结果可能含本机路径和确认指纹，限管理端使用。

```json
{"set":"protenix.v1"}
```

`message` 提供摘要，下载关闭或缺来源时 `guidance` 补充管理员核对提示。是否允许确认看 `can_prepare`，不解析提示文字或确认指纹。只有存在缺项、策略允许、所有缺项都有格式有效的来源且当前没有进程持有集合锁时，才允许确认。查询不访问远端，无法判断来源是否在线。归档来源须分别提供整包和包内文件的 SHA-256。整包摘要缺失、格式无效或与成员摘要相同时，缺失的成员记入 `missing_sources`。已在本地通过校验的文件不受此项影响。

| 检查结果 | 管理员看到的内容 |
| --- | --- |
| `ready` | 当前清单已通过文件校验。业务能否提交另看 `resource.availability`。 |
| `download_disabled` 或 `source_missing` | `missing` 列出缺项，`missing_sources` 标出其中缺少有效来源的文件。下载关闭时也报告缺来源。已校验通过的文件无需来源。 |
| `invalid` | `invalid_file` 标出首个校验失败的文件。检查到此为止，保留原文件。 |
| 正在准备 | 有进程持有当前集合的锁。最近一次传输记录可能滞后。任务的排队、执行和结束状态以 `task.get` 为准。 |
| `awaiting_confirmation`、`interrupted`、`failed` 或 `cancelled` | 核对缺项和分片后再确认。若历史记录仍为传输中，但已无持锁进程且缺项仍待准备，显示 `interrupted`。 |

`file` 是从零开始的清单位置。`file_count` 为清单项数，`file_name` 为当前成员的文件名。`downloaded_bytes` 和 `total_bytes` 沿用原始字节数，下载归档时对应整包，提取时对应当前成员。`bytes_per_second` 来自同一文件及下载阶段的连续采样，暂停更新后省略。新增的计数和速率用十进制字符串。`progress_text` 提供与终端相同的可读进度。`file_ready` 表示单个文件校验完成，整组校验完成后才返回 `ready`。

管理页自动跟踪当前所选集合。管理员在终端执行 `prepare` 时，已打开的管理页也能发现传输，重新打开页面会读取当前记录。`partials` 按缺失路径报告本地分片，`bytes` 和 `total` 为十进制字符串。`pending_verification` 表示本地分片与清单相符，确认后还要复核远端身份和范围请求支持情况。`restart` 表示现有分片无法复用。查询不删除分片。

## 3.4. resource.prepare

仅管理员能显式提交资源准备任务。沿用现有下载策略和清单确认，后台执行前复核权限。

```json
{"set":"<集合 ID>","confirmation_token":"<当前清单的确认指纹>"}
```

`confirmation_token` 只标识清单。受理前重新检查准备条件和指纹。当前集合不可准备时返回 `10002`，允许准备但确认已失效时返回 `10003`，两种情况均不写任务。已入队后若清单发生变化，执行时也会拒绝旧确认。管理员需要刷新、核对变化并重新确认。

# 4. 数据与并发纪律

同一集合的可用性检查串行读取，复用现有文件校验机制。进程在内存中保留上次日志文本用于去重。启动和后续状态变化会记录集合及缺失文件名，不记录完整路径或确认指纹。查询不触发传输，没有定时扫描。仅资源文件变化时可刷新复查。CLI 每次读取磁盘配置，运行中的服务使用启动时加载的配置。修改 `conf/config.yaml` 后应重启对应的用户服务再复查。

# 5. 验收边界

一个套件缺件时，另一个套件、输入校验和历史查询应独立可用。页面显示的是最近一次检查，服务端拒绝未就绪的直接或组合提交，返回 `isError=true` 且不分配任务 ID。检查通过只代表本次环境与资源门槛通过，参数限制和执行期校验仍然生效。

# 6. 实现进度

- [ ] 🟡 DONE — 四种协议在本机回环监听上验证了权限、缺项计数、来源缺项和文件恢复。浏览器已验证管理员查看详情、切换集合和刷新，未验收外部网络部署。
- [ ] 🟡 DONE — 本机完成脱敏摘要、入队限制和 Web 联动验证。使用临时 SQLite 和测试文件，真实安装及运行验收待补。
- [ ] 🟡 DONE — 本机验证关闭下载、缺来源、清单变更、校验失败、角色限制和中断恢复。浏览器确认后由后台任务续传本机测试文件，未验证真实上游或生产宿主。
