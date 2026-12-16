# 开发手册

根目录 [README.md](../../README.md) 是按用途分类的短地图。本目录是开发说明的统一入口；调试单独见 [调试手册](debug.md)。

成品文档仍在原处，不搬家：

- 服务与 API：[docs/bb_service](../bb_service/)
- [原生打包与发版](../bb_build/native_release.md) 和 [历史验收记录](../bb_build/)
- 上游资源与单包说明：[docs/bb_upstream](../bb_upstream/)

项目契约以 [AGENTS.md](../../AGENTS.md) 为准。源码不要写文件头叙事注释；有必要留的函数注释只写该函数干什么、怎么用。

| 页面 | 内容 |
|---|---|
| [目录与包职责](layout.md) | 按提交查看[主仓工程树](layout.md#主仓工程树)，定位服务、两套 Web、构建和安装代码 |
| [构建、打包与发版](build.md) | `build.sh` 本机构建、Linux `pack`、SDK、预构建配置和发版上传 |
| [上游版本选择](build.md#上游版本选择)与[包内示例](build.md#包内示例) | 显式更新子模块。源码保留 `example_test/`，新包用 `example_datas/` |
| [开发环境准备](build.md#开发环境准备) | `prepare_runtime.sh` 的显式选择与 `check_host_env.sh` 的只读检查 |
| [安装规则](install.md) | 独立包与整合包怎么装，以及前缀、权限与自启约束 |
| [在线升级](online_update.md) | 手动 update/rollback、校验、备份与回退 |
| [计算套件](suites.md) | Protenix / PXDesign 包装、双环境和安装脚本 |
| [调试手册](debug.md) | 运行模式、配置、端口、test_ui、GoLand 与 Mac/Spark 远程调试 |
