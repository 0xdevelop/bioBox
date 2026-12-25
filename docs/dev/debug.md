# 调试手册

本页只写调试需要的事实。构建、打包和发版入口见 [构建、打包与发版](build.md)；安装见 [安装规则](install.md)。任务查询与只读步进的页面操作见 [任务操作说明](../bb_service/task_operations.md)。

## 运行模式与配置

运行模式在构建时写入 `main.mRunMode`，不是 URL 参数，也不是配置开关。不要用 release 二进制假装打开调试模式。

| 模式 | 怎么得到 | 配置文件 | test_ui（`test_ui_cfg.enabled` 缺席时） |
|---|---|---|---|
| debug | `go run .`、GoLand `bioBox-debug` / `bioBox-remote-debug`，或 `bash ./build.sh debug` | 当前工作目录下的 `./example_files/config_local.yaml` | 默认开 |
| test | `bash ./build.sh test`；Linux 包用 `bash ./build.sh pack test linux_<arch>` | 可执行文件目录中的 `conf/config.yaml`（由启动时 `ExecutableDir` 解析，不再用 CWD 相对的 `./conf/config.yaml` 覆盖） | 默认开 |
| release | `./build.sh`、`./build.sh all` 或 `./build.sh release`，Linux 交付包用 `./build.sh pack release linux_<arch>` | 同上，可执行文件目录中的 `conf/config.yaml` | 默认关 |

本机主程序在 `build/local/<mode>/bioBox/`。`./build.sh all test` 和 `./build.sh all debug` 分别等同 `./build.sh test` 和 `./build.sh debug`。构建不检测或安装运行环境，开发环境准备见 [独立入口](build.md#开发环境准备)。

显式 `test_ui_cfg.enabled: true` / `false` 覆盖上表缺省。release 缺省不加载调试页；正式服务可以直接调任务 API，不依赖 test_ui。`go run .` 在 `mRunMode` 为空时按 debug 处理。

如果在首次启动服务前执行 `bioBox resource status <集合 ID>`，新生成的配置会保留调试台的监听地址和端口，省略 `test_ui_cfg.enabled`。服务启动时按上表决定是否监听。升级保留原配置，已有的显式开关继续生效。

`example_files/config_local.yaml` 已被 gitignore。文件不存在或为空时，按代码缺省生成（端口从 17168 起，只绑 `127.0.0.1`）。也可从 `example_files/config_example.yaml` 复制后再改；示例文件里若仍是 `13001` 起的端口，只是示例，不是代码缺省，也不会被安装拷贝。

## 默认端口

生成缺省从 `17168` 起，只绑 `127.0.0.1`：

| 服务 | 端口 |
|---|---|
| JSON-RPC | 17168 |
| MCP | 17169 |
| test_ui | 17170 |
| WebSocket | 17171 |
| gRPC | 17172 |
| frontend | 17173 |

改码重测前按端口精确结束旧进程再启动。test_ui 对外文档页是 `http://127.0.0.1:<test_ui-port>/docs_api`。

## 本机匿名检查

| 执行位置 | 匿名检查命令 |
| --- | --- |
| 仓库根目录 | `./example_test/bbcall.sh --check` |
| 新主程序包的 `bioBox/` 目录或安装前缀 | `./example_datas/bbcall.sh --check` |

脚本随主仓提供，本机未检出子模块也可用。示例来源可查包内 [`example_datas/INDEX.md`](build.md#包内示例)。已发布的 `v0.0.14` 不含新目录和此选项。

检查只向 `127.0.0.1` 的 JSON-RPC 端口匿名调用公开方法 `test`，默认端口为 `17168`，可用 `BIOBOX_JSONRPC_PORT` 指定。检查忽略远端地址和凭证，不上传文件，只报告成功或失败。结果仅说明本机公开调用是否可用，不覆盖宿主依赖、登录或业务验收。

## GoLand 与 Mac / Spark

仓库 `.run/` 里有两个 Go 运行配置，都会在编译主包前构建 test_ui 和业务 Web（`bb_test_ui/web` 的 bun build，以及 `gen-frontend`）：

- `bioBox-debug`：在本机编译并启动 Go 服务，适合直接调本地 Go。
- `bioBox-remote-debug`：断点打在 Mac 的 GoLand 里，Go 进程、SQLite 和两套计算工具都在 Spark 上运行。配置里的 SSH 目标指向 Spark，并在远端编译启动。

不要把 Spark 上的路径当成 Mac 上的路径，也不要用本机 release 包去模拟上述调试模式。

不经过 `build.sh` 时，先在仓库根执行 `./gen_test_ui.sh && ./gen_frontend.sh`（`dist/` 不进仓，缺产物时 `go build` / `go run` 会失败），再 `go run .` 或 `go build -o bioBox .`。需要 Go（版本见 `go.mod`）和 bun。

## 用临时进程看调试页

若要在隔离目录里跑 test 模式进程并打开 `flow_debug.html`，步骤、鉴权与作业目录约束见 [任务操作说明](../bb_service/task_operations.md#隔离运行调试页)。不要把临时进程接到正式队列库，也不要为调试把监听扩大到公网。
