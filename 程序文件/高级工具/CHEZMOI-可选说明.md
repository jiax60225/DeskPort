# chezmoi 可选说明

chezmoi 适合长期管理少量、安全、可版本化的配置文件；它不是完整电脑迁移工具。

建议逐项管理：
- 清理过的 PowerShell Profile
- Git 的安全全局配置
- Windows Terminal settings.json
- 不含密码的 Maven settings.xml 模板

不要纳入：
- `.ssh`
- `.git-credentials`
- Codex `auth.json` / credentials
- Maven `settings-security.xml`
- 数据库密码、私服密码、API Token

安装：
```powershell
winget install --id twpayne.chezmoi --exact
```

首次使用前阅读 chezmoi 官方 Quick Start。逐项 `chezmoi add` 后先执行 `chezmoi diff` 检查，再提交到私有 Git 仓库。不要对整个用户目录批量 add。
