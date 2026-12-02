# 开发详情

这里只放 README 目录树里写不下的开发说明。根目录 [README.md](../../README.md) 的目录树每项只保留短介绍，详情链到本目录对应页。

成品文档仍在原处，不搬家：

- 服务与 API：[docs/bb_service](../bb_service/)
- 构建、发版与验收记录：[docs/bb_build](../bb_build/)
- 上游资源与单包说明：[docs/bb_upstream](../bb_upstream/)

项目契约以 [AGENTS.md](../../AGENTS.md) 为准。源码不要写文件头叙事注释；有必要留的函数注释只写该函数干什么、怎么用。

| 页面 | 内容 |
|---|---|
| [目录与包职责](layout.md) | 顶层 Go 包和主要子目录各自做什么 |
| [构建、打包与发版](build.md) | `build.sh`、脚本、SDK、预构建配置、发版上传 |
| [安装规则](install.md) | 整合包 `install_bioBox.sh` 的前缀、权限与自启 |
| [计算套件](suites.md) | Protenix / PXDesign 包装、双环境和安装脚本 |
