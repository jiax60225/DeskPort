# DeskPort（随迁）

把常用软件的配置带到另一台 Windows 11 电脑。可以直接写入 U 盘，也可以先备份到本机，之后在完成页发送这一次的备份。新电脑不需要预装 DeskPort，也不用解压迁移数据。

## 第一次使用

在旧电脑上下载并解压本仓库源码，或使用 Git 克隆。保留 `程序文件` 目录，双击根目录的 `DeskPort.wsf`。两台电脑都需要允许 Windows 脚本宿主和 Windows PowerShell 5.1 运行。若组织策略阻止运行，请联系管理员。

1. **选软件**。点击「调整范围」选择需要的软件和配置。仓库默认只启用 Notepad++。确认后关闭相关软件。
2. **选位置**。插入可信的 U 盘，核对盘符，点击「开始迁移」。多块设备同时连接时需手动选择。请等校验完成后再安全弹出。
3. **在新电脑恢复**。双击 U 盘里的 `恢复工作环境.wsf`，核对来源、时间和待写入项，点击「一键恢复」。完成前不要拔出设备。

### 先备份到本机

选择「这台电脑」，点击「备份到本机」。完成页只有一个主按钮，随保存位置改变。

| 选择 | 按钮和结果 |
| --- | --- |
| 这台电脑 | 「打开备份位置并完成」选中恢复入口并关闭窗口。 |
| U 盘 | 「发送到 U 盘并完成」写入本次备份和恢复工具，校验后打开目标位置。 |
| 移动硬盘或其他文件夹 | 「选择位置并发送」可选本地盘符下的目录，取消后仍留在完成页。 |

发送时使用刚才校验过的配置，不会重新扫描软件，也不会带上历史备份。请将恢复入口与旁边的 `DeskPortData` 保持在一起。恢复入口会选择时间最新且具有 `ready` 标记的版本。中断的版本会被跳过，已有版本仍会占用空间。

如需单文件归档，选择「高级选项 · 导出 ZIP 文件」。将 `恢复包\复制到新电脑.zip` 全部解压后，双击 `开始恢复.wsf`。旧版归档请使用各自附带的入口。

## 数据安全与撤销

**备份未加密。** 请只运行来自可信设备的恢复工具。SHA-256 可检查内容是否损坏，无法证明来源可信。备份前请检查 SQL、脚本、插件设置和自定义配置中的内嵌凭据。

恢复会先预览，确认后才写入。已有文件内容相同则跳过，覆盖前保存原文件。部分文件失败时，结果页会显示失败原因和可处理的项目。

在完成页点「撤销本次恢复」，或在快照目录中运行 `一键回滚.cmd`。撤销会还原覆盖的文件、移除本次新增文件，跳过恢复后已修改的文件和校验失败的快照。撤销不卸载软件，也不涵盖 IDEA 的原生导入。

## 模块范围

| 模块 | 处理内容 | 默认不迁移 |
|---|---|---|
| Notepad++ | 常用 XML 设置、快捷键、主题、自定义语言、插件配置及同架构插件目录 | 会话、未保存文档、已禁用插件 |
| DBeaver | 连接元数据、SQL Scripts、UI settings；驱动可选 | 密码/凭据、整个 workspace |
| IntelliJ IDEA | options、plugins、keymaps、templates、codestyles、inspection | 缓存、索引、项目源码 |
| Codex | config.toml、AGENTS.md、rules、skills | auth.json、令牌、会话历史 |
| PowerShell | Profile；Scripts/Modules 可选 | 命令历史 |
| Windows Terminal | settings.json、Fragments | 字体文件 |
| Git | .gitconfig、.gitignore_global（尝试脱敏） | .ssh、.git-credentials |
| Maven | settings.xml、toolchains.xml（XML 凭据脱敏） | settings-security.xml、本地仓库 |
| JDK | PATH 和 JAVA_HOME 中的 java、javac 版本与路径，另可单独备份环境线索 | 直接复制 JDK 安装目录 |

## 特殊情况

**IDEA 跨版本**。优先恢复到同版本。只有一个不同版本时，键位、模板等按匹配结果恢复，主设置只整理允许列表内的 XML。先在 IDEA 中导出当前设置，再点「导入 IDEA 主设置」，通过 File → Manage IDE Settings → Import Settings 导入生成的 `idea-settings.zip`。存在多个候选版本且无法匹配时会跳过。

**环境清单**。JDK 和 PowerShell 清单可在预览中查看。仅有清单时不会写入配置。路径与版本信息用于在新电脑上核对环境。

**缺少软件**。可选安装默认关闭。仅为 `程序文件/config/software.json` 中核实包 ID 并显式启用的软件提供 WinGet 安装入口。安装需单独确认，之后会重新检测。

## 文件位置

| 内容 | 位置 |
| --- | --- |
| 本地恢复入口 | `恢复包\本地迁移\恢复工作环境.wsf` |
| 备份源文件和日志 | `程序文件\transfer` |
| 便携版恢复报告 | `DeskPortData\对应版本\transfer\reports` |
| 恢复前快照 | `%LOCALAPPDATA%\DeskPort\pre-restore` |
| 高级菜单 | `程序文件\高级工具\Start-DeskPort.cmd` |

迁移范围保存在 `程序文件/config/migration.json`，可分别控制每个软件的启用状态和各子项的备份、恢复开关。手动备份默认保存在 `D:\DeskPortBackup`。

## 开发验证

在 Windows PowerShell 5.1 下从仓库根目录运行。测试使用 `.tmp` 下的隔离样例，不需要连接真实 U 盘。

```powershell
powershell.exe -NoProfile -STA -File .\程序文件\Test-DeskPortEngine.ps1
powershell.exe -NoProfile -STA -File .\程序文件\Test-DeskPort.ps1
```
