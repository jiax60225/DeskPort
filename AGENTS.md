# DeskPort 工作约定

下述脚本文件均位于 `程序文件/`，路径按目录约定解析。

本项目通过 PowerShell 5.1 备份和恢复 Windows 软件配置，本地备份默认生成单个 WSF 或 JS 文件，也可导出 ISO 镜像、标准 ZIP 或写入 U 盘及指定目录。

- DeskPort.ps1：备份、校验、恢复调度；RollbackRestore.ps1：快照回滚入口。
- DeskPort.xaml 为共用 WPF 窗口，MigrationSettings.ps1 管理范围、设备和备份，MigrationUI.ps1 提供恢复预览和结果。
- DeskPort.wsf 打开 Wizard。单文件 WSF 和 JS 直接打开，ISO 装载后或 ZIP 解压后运行 `开始恢复.wsf`，U 盘便携版运行 `恢复工作环境.wsf`，由 Import -Gui 按当前电脑识别软件。JS 直接进入 Import -Gui -SingleFile，其他入口共用 StartDeskPortGui.ps1。来源电脑名只用于显示。软件安装由独立按钮确认。
- MigrationTargets.ps1 和 NotepadPlusPlus.ps1：目标识别；config：迁移开关。
- 使用说明见 README.md，当前状态与验证见 ROADMAP.md。
- 恢复及回滚验证运行 `程序文件/Test-DeskPortEngine.ps1`，界面验证运行 `程序文件/Test-DeskPort.ps1`。样例写入项目 `.tmp/`，不接触实际用户配置。
- 修改恢复运行依赖时同步核对 BuildRestorePackage.ps1 的打包文件清单。

## 目录约定

- 根目录只保留 `DeskPort.wsf` 作为启动入口，使用说明、项目规范和进度文档也放在根目录。
- `程序文件/` 保存运行脚本、config 配置与 transfer 备份数据，脚本相对依赖以该目录为根。
- `程序文件/高级工具/` 保存兼容的 CMD 入口和可选工具说明。旧打包入口统一调用同目录的 `DeskPort.cmd`，再启动根目录的 `DeskPort.wsf`。
- PublishPortable.ps1 将独立版本写入 `DeskPortData/`，校验后最后创建 `ready`。入口只打开时间最新且已完成的版本。不得覆盖同名的其他启动文件。
- 新备份使用 `DeskPortBackup_` 前缀。读取历史备份时兼容 `OfficeBackup_`，按时间部分排序。对已识别的早期便携入口保留兼容的外层目录名和启动脚本。
- `SingleFile.ps1` 发布到 `恢复包/`。预计 WSF 不超过 512 KB 时使用 WSF，否则由 `RestoreBackup.js.in` 生成 JS，两种入口均须通过 `/verify`。单文件按扩展名使用「随迁」「随迁2」等可用短名，不覆盖已有文件。显式选择 ISO 时使用 Windows IMAPI 生成镜像，使用系统 tar 读回并核对。单文件恢复的报告和日志存放在本机 `%LOCALAPPDATA%\DeskPort`。
- 自定义范围仅允许用户选择的配置文件或目录。备份和恢复都要核对相对路径与排除规则，禁止扩大内置敏感模块的恢复范围。
- `恢复包/本地迁移/` 保留旧版目录备份。可选的 `恢复包/复制到新电脑.zip`，通过解压和 SHA-256 校验后才发布。旧成品保存在 `恢复包/历史版本/`。
- 构建临时内容统一放在根目录 `.tmp/`，不放在程序文件内。

- IDEA 跨版本主设置通过独立允许列表整理后交由 IDEA 导入，禁止直接放开整个 options 目录覆盖；本工具的撤销仅覆盖自身写入，不涵盖 IDEA 原生导入。
