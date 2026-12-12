#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet("Menu","Scan","Backup","Restore","Verify","Install","Export","Import","Settings","Package","Wizard")]
    [string]$Mode = "Menu",
    [string]$BackupSet,
    [switch]$Gui,
    [switch]$SingleFile,
    [switch]$IsoImage,
    [string]$PackageConfigJson,
    [string]$PortableRoot
)
$script:DeskPortVersion = "3.0.0"
$ErrorActionPreference = "Stop"
Write-Host ("DeskPort v{0} | Script: {1}" -f $script:DeskPortVersion, $MyInvocation.MyCommand.Path) -ForegroundColor DarkCyan
$Base = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $Base 'NotepadPlusPlus.ps1')
. (Join-Path $Base 'MigrationUI.ps1')
$ConfigPath = Join-Path $Base "config\migration.json"
$SoftwarePath = Join-Path $Base "config\software.json"
$script:Cfg = $null
$privateFiles = @(
    'auth.json', 'credentials-config.json', 'settings-security.xml', 'NppFTP.xml', '.git-credentials', '.netrc', '_netrc',
    '.env', '.env.*', 'id_rsa', 'id_dsa', 'id_ecdsa', 'id_ed25519', '*.pem', '*.key', '*.kdbx', '*.pfx', '*.p12'
)
$privateDirectories = @('.ssh', '.gnupg')

function ReadMigrationConfig([string]$Json) {
    $script:Cfg = $null
    try {
        $raw = if ($PSBoundParameters.ContainsKey('Json')) { $Json } else { Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 }
        if (-not $raw -or -not $raw.TrimStart().StartsWith('{')) { throw "配置应为 JSON 对象。" }
        $config = ConvertFrom-Json -InputObject $raw
        if ($config.modules -isnot [pscustomobject]) { throw "modules 应为 JSON 对象。" }

        if ($config.PSObject.Properties['global']) {
            if ($config.global -isnot [pscustomobject]) { throw "global 应为 JSON 对象。" }
            $root = $config.global.PSObject.Properties['backupRoot']
            if ($root -and ($root.Value -isnot [string] -or [string]::IsNullOrWhiteSpace($root.Value))) {
                throw "global.backupRoot 应为非空字符串。"
            }
            $snapshot = $config.global.PSObject.Properties['createPreRestoreBackup']
            if ($snapshot -and $snapshot.Value -isnot [bool]) { throw "global.createPreRestoreBackup 应为布尔值。" }
        }

        foreach ($module in $config.modules.PSObject.Properties) {
            $modulePath = "modules.$($module.Name)"
            if ($module.Value -isnot [pscustomobject]) { throw "$modulePath 应为 JSON 对象。" }
            $enabled = $module.Value.PSObject.Properties['enabled']
            if ($enabled -and $enabled.Value -isnot [bool]) { throw "$modulePath.enabled 应为布尔值。" }
            $items = $module.Value.PSObject.Properties['items']
            if (-not $items) { continue }
            if ($items.Value -isnot [pscustomobject]) { throw "$modulePath.items 应为 JSON 对象。" }
            foreach ($item in $items.Value.PSObject.Properties) {
                $itemPath = "$modulePath.items.$($item.Name)"
                if ($item.Value -isnot [pscustomobject]) { throw "$itemPath 应为 JSON 对象。" }
                foreach ($name in 'backup', 'restore') {
                    $flag = $item.Value.PSObject.Properties[$name]
                    if ($flag -and $flag.Value -isnot [bool]) { throw "$itemPath.$name 应为布尔值。" }
                }
            }
        }
        $script:Cfg = $config
    } catch {
        throw "迁移配置无效（$ConfigPath）：$($_.Exception.Message)"
    }
}

function Prop($Object, [string]$Name, $Default = $null) {
    if ($null -eq $Object) { return $Default }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p) { return $Default }
    return $p.Value
}
function BackupRoot {
    if ($Mode -in 'Export','Import','Package') { return ResolveContainedPath $Base 'transfer' }
    $v = [string](Prop (Prop $script:Cfg "global") "backupRoot" "D:\DeskPortBackup")
    return [Environment]::ExpandEnvironmentVariables($v)
}
function GetDeskPortReportRoot {
    if ($Mode -eq 'Import' -and ($SingleFile -or [IO.DriveInfo]::new([IO.Path]::GetPathRoot($Base)).DriveType -eq 'CDRom')) {
        return ResolveContainedPath $env:LOCALAPPDATA 'DeskPort'
    }
    return BackupRoot
}
function Log([string]$Message, [string]$Level = "INFO") {
    $dir = Join-Path (GetDeskPortReportRoot) "logs"
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $line = "{0} [{1}] {2}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"),$Level,$Message
    Add-Content -LiteralPath (Join-Path $dir "DeskPort.log") -Value $line -Encoding UTF8
    Write-Host $line
}
function Enabled([string]$Module,[string]$Item,[string]$Action,$Config=$script:Cfg) {
    $m = Prop (Prop $Config "modules") $Module
    if (-not [bool](Prop $m "enabled" $false)) { return $false }
    $i = Prop (Prop $m "items") $Item
    return [bool](Prop $i $Action $false)
}
function AddSpec($List,[string]$M,[string]$I,[string]$P,[string]$Kind="File",[string]$Transform="None",[bool]$CanRestore=$true,[string]$PortablePath) {
    if ($Kind -eq "Generated" -or (Test-Path -LiteralPath $P)) {
        $List.Add([pscustomobject]@{Module=$M;Item=$I;Path=$P;Kind=$Kind;Transform=$Transform;CanRestore=$CanRestore;PortablePath=$PortablePath}) | Out-Null
    }
}
function GetCustomFileExclusions {
    $privateFiles + @(
        '*.exe','*.dll','*.cmd','*.bat','*.ps1','*.psm1','*.vbs','*.js','*.wsf','*.lnk','*.msi','*.com','*.scr','*.hta','*.url',
        '*token*','*password*','*credential*','*secret*','Cookies','Login Data','Local State','.gitconfig','.npmrc','.pypirc','.bashrc','.profile','.zshrc'
    )
}
function GetCustomDirectoryExclusions {
    $privateDirectories + @(
        '.git','.aws','.azure','.kube','.codex','.m2','JetBrains','DeskPort','DeskPortData','DBeaverData','Startup',
        'User Data','Cache','Code Cache','GPUCache','Credentials','Vault','Protect','WindowsPowerShell','PowerShell'
    )
}
function ResolveCustomSetting([string]$PortablePath,[string]$Kind) {
    if ($Kind -notin 'File','Directory' -or $PortablePath -notmatch '^%(APPDATA|LOCALAPPDATA|USERPROFILE|MYDOCUMENTS)%\\(.+)$') {
        throw '请选择当前用户的 AppData、文档或用户目录中的配置文件或应用子目录。'
    }
    $relative = $Matches[2]
    $token = $Matches[1]
    $parts = $relative -split '[\\/]'
    $blockedFiles = GetCustomFileExclusions
    $blockedDirs = GetCustomDirectoryExclusions
    if (($parts | Where-Object { $_ -in $blockedDirs }) -or
        ($token -eq 'USERPROFILE' -and $parts[0] -in 'AppData','Documents','Desktop','Downloads','Pictures','Videos','Music' -and ($parts.Count -eq 1 -or $parts[0] -eq 'AppData')) -or
        ($token -in 'APPDATA','LOCALAPPDATA' -and $parts[0] -in 'Microsoft','Packages','Programs','Temp','Google','Mozilla','BraveSoftware') -or
        ($blockedFiles | Where-Object { $parts[-1] -like $_ })) {
        throw '该路径包含隐私数据、程序或需要专门处理的配置。请使用内置选项，或改选单独的普通设置文件。'
    }
    $path = ExpandPortable $PortablePath
    if ((Portable $path) -ne $PortablePath) { throw '请选择应用自己的配置子目录。' }
    return $path
}

function GetSpecs($Config=$script:Cfg,[switch]$RequireCustom) {
    $L = New-Object 'System.Collections.Generic.List[object]'
    if ($Config.modules.notepadpp.enabled) { AddNppSpecs $L (GetNppInstall) }
    $userProfile = $env:USERPROFILE; $app = $env:APPDATA; $local = $env:LOCALAPPDATA
    $docs = [Environment]::GetFolderPath("MyDocuments", "DoNotVerify")

    # DBeaver: deliberately avoid copying the entire workspace.
    $db = Join-Path $app "DBeaverData"
    if (Test-Path $db) {
        foreach ($ws in @(Get-ChildItem $db -Directory -ErrorAction SilentlyContinue | Where-Object Name -Match '^workspace')) {
            $g = Join-Path $ws.FullName "General"
            AddSpec $L "dbeaver" "connections" (Join-Path $g ".dbeaver\data-sources.json") "File" "Json"
            AddSpec $L "dbeaver" "connections" (Join-Path $g ".dbeaver\.dbeaver-data-sources.xml") "File" "Xml"
            AddSpec $L "dbeaver" "sqlScripts" (Join-Path $g "Scripts") "Directory"
            AddSpec $L "dbeaver" "uiSettings" (Join-Path $ws.FullName ".metadata\.plugins\org.eclipse.core.runtime\.settings") "Directory"
        }
        AddSpec $L "dbeaver" "drivers" (Join-Path $db "drivers") "Directory"
    }
    AddSpec $L "dbeaver" "drivers" (Join-Path $userProfile ".dbeaver-drivers") "Directory"

    # IntelliJ IDEA: settings only; no system/cache/index directories.
    $jb = Join-Path $app "JetBrains"
    if (Test-Path $jb) {
        foreach ($ide in @(Get-ChildItem $jb -Directory -ErrorAction SilentlyContinue | Where-Object Name -Match '^(IntelliJIdea|IdeaIC|IdeaIU)')) {
            foreach ($pairText in @(
                "settings|options","plugins|plugins","keymaps|keymaps",
                "templates|templates","codeStyles|codestyles","inspections|inspection"
            )) {
                $pair = $pairText.Split('|')
                AddSpec $L "idea" $pair[0] (Join-Path $ide.FullName $pair[1]) "Directory"
            }
        }
    }

    # Codex: no auth.json, tokens, sessions or history.
    $cx = Join-Path $userProfile ".codex"
    AddSpec $L "codex" "config" (Join-Path $cx "config.toml") "File" "Toml"
    AddSpec $L "codex" "agents" (Join-Path $userProfile "AGENTS.md") "File" "Text"
    AddSpec $L "codex" "agents" (Join-Path $cx "AGENTS.md") "File" "Text"
    AddSpec $L "codex" "rules" (Join-Path $cx "rules") "Directory"
    AddSpec $L "codex" "skills" (Join-Path $cx "skills") "Directory"

    # PowerShell profiles; scripts/modules are opt-in.
    if ($docs) {
        foreach ($shellDir in 'PowerShell','WindowsPowerShell') {
            $profileDir = Join-Path $docs $shellDir
            AddSpec $L "powershell" "profile" (Join-Path $profileDir "Microsoft.PowerShell_profile.ps1") "File" "Text"
            AddSpec $L "powershell" "scripts" (Join-Path $profileDir "Scripts") "Directory"
            AddSpec $L "powershell" "modules" (Join-Path $profileDir "Modules") "Directory"
        }
    }
    AddSpec $L "powershell" "inventory" "__GENERATED__" "Generated" "None" $false

    # Windows Terminal stable/preview.
    $pkgs = Join-Path $local "Packages"
    if (Test-Path $pkgs) {
        foreach ($t in @(Get-ChildItem $pkgs -Directory -ErrorAction SilentlyContinue | Where-Object Name -Match '^Microsoft\.WindowsTerminal(Preview|Canary)?_')) {
            $s = Join-Path $t.FullName "LocalState"
            AddSpec $L "windowsTerminal" "settings" (Join-Path $s "settings.json") "File" "Jsonc"
            AddSpec $L "windowsTerminal" "fragments" (Join-Path $s "Fragments") "Directory"
        }
    }
    $unpackaged = Join-Path $local 'Microsoft\Windows Terminal'
    AddSpec $L "windowsTerminal" "settings" (Join-Path $unpackaged "settings.json") "File" "Jsonc"
    AddSpec $L "windowsTerminal" "fragments" (Join-Path $unpackaged "Fragments") "Directory"

    # Git: no .ssh or .git-credentials.
    AddSpec $L "git" "config" (Join-Path $userProfile ".gitconfig") "File" "Git"
    AddSpec $L "git" "ignore" (Join-Path $userProfile ".gitignore_global") "File"

    # Maven: credentials redacted; settings-security.xml and local repository excluded.
    $m2 = Join-Path $userProfile ".m2"
    AddSpec $L "maven" "settings" (Join-Path $m2 "settings.xml") "File" "Xml"
    AddSpec $L "maven" "toolchains" (Join-Path $m2 "toolchains.xml") "File" "Xml"

    AddSpec $L "jdk" "inventory" "__GENERATED__" "Generated" "None" $false
    AddSpec $L "jdk" "environment" "__GENERATED__" "Generated" "None" $false
    foreach ($entry in $Config.modules.PSObject.Properties | Where-Object Name -Match '^custom_[a-f0-9]{32}$') {
        if (-not (Enabled $entry.Name 'settings' 'backup' $Config)) { continue }
        $item = $entry.Value.items.settings
        $source = ResolveCustomSetting $item.path $item.kind
        $type = if ($item.kind -eq 'File') { 'Leaf' } else { 'Container' }
        if (-not (Test-Path -LiteralPath $source -PathType $type)) {
            if ($RequireCustom) { throw "找不到自定义配置 $($item.path)，请在「调整范围」中重新选择或取消勾选。" }
            continue
        }
        AddSpec $L $entry.Name 'settings' $source $item.kind 'None' $true $item.path
    }
    return $L.ToArray()
}
function Portable([string]$Path) {
    if ($Path -eq "__GENERATED__") { return $Path }
    $docs = [Environment]::GetFolderPath("MyDocuments", "DoNotVerify")
    $roots = @()
    if ($docs) { $roots += @($docs,"%MYDOCUMENTS%") }
    if ($env:APPDATA) { $roots += @($env:APPDATA,"%APPDATA%") }
    if ($env:LOCALAPPDATA) { $roots += @($env:LOCALAPPDATA,"%LOCALAPPDATA%") }
    if ($env:USERPROFILE) { $roots += @($env:USERPROFILE,"%USERPROFILE%") }
    for ($i=0; $i -lt $roots.Count; $i+=2) {
        $r = [string]$roots[$i]; $token = [string]$roots[$i+1]
        if ($Path.StartsWith(($r.TrimEnd('\') + '\'),[StringComparison]::OrdinalIgnoreCase)) { return $token + $Path.Substring($r.Length) }
    }
    return $Path
}
function ResolveContainedPath([string]$Root,[string]$Relative) {
    $parts = $Relative -split '[\\/]'
    if (-not $Root -or @($parts | Where-Object {
        -not $_ -or $_ -match '[<>:"|?*\x00-\x1f]|[ .]$' -or
        $_ -match '^(?i:CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\.|$)'
    }).Count) {
        throw "无效的相对路径：$Relative"
    }
    $path = [IO.Path]::GetFullPath($Root)
    foreach ($part in @('') + $parts) {
        if ($part) { $path = Join-Path $path $part }
        $entry = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        if ($entry -and ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw [IO.IOException]::new("路径包含重解析点：$path")
        }
    }
    return $path
}
function ExpandPortable([string]$Path) {
    if ($Path -notmatch '^(%USERPROFILE%|%APPDATA%|%LOCALAPPDATA%|%MYDOCUMENTS%)[\\/](.+)$') {
        throw "无效的恢复目标：$Path"
    }
    $relative = $Matches[2]
    $root = switch ($Matches[1]) {
        '%USERPROFILE%' { $env:USERPROFILE }
        '%APPDATA%' { $env:APPDATA }
        '%LOCALAPPDATA%' { $env:LOCALAPPDATA }
        '%MYDOCUMENTS%' { [Environment]::GetFolderPath("MyDocuments", "DoNotVerify") }
    }
    return ResolveContainedPath $root $relative
}
function GetBackupFiles([string]$Directory,[switch]$IncludeDirectories,[switch]$ExcludePrivate) {
    foreach ($entry in Get-ChildItem -LiteralPath $Directory -Force) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw [IO.IOException]::new("目录内包含重解析点：$($entry.FullName)")
        }
        if ($entry.PSIsContainer) {
            if ($ExcludePrivate -and $entry.Name -in $privateDirectories) { continue }
            if ($IncludeDirectories) { $entry }
            GetBackupFiles $entry.FullName -IncludeDirectories:$IncludeDirectories -ExcludePrivate:$ExcludePrivate
        } elseif (-not $ExcludePrivate -or -not @($privateFiles | Where-Object { $entry.Name -like $_ }).Count) {
            $entry
        }
    }
}
function TestBackupSet([string]$SetPath,[string]$HashFile="sha256.json") {
    $hashPath = ResolveContainedPath $SetPath $HashFile
    $checks = Get-Content -LiteralPath $hashPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $indexed = @{}
    foreach ($entry in @($checks)) {
        $filePath = ResolveContainedPath $SetPath $entry.file
        if ($indexed.ContainsKey($filePath) -or $filePath -eq $hashPath -or $entry.sha256 -notmatch '^[a-fA-F0-9]{64}$') {
            throw "无效或重复的 SHA-256 记录：$($entry.file)"
        }
        if (-not (Test-Path -LiteralPath $filePath -PathType Leaf) -or
            (Get-FileHash -LiteralPath $filePath -Algorithm SHA256).Hash -ne $entry.sha256) {
            throw "SHA-256 校验失败或文件缺失：$($entry.file)"
        }
        $indexed[$filePath] = $true
        if ($indexed.Count % 500 -eq 0) {
            Write-Host "正在校验备份文件：$($indexed.Count) / $($checks.Count)"
        }
    }
    if (-not $indexed.ContainsKey((ResolveContainedPath $SetPath "manifest.json"))) {
        throw "SHA-256 清单缺少 manifest.json。"
    }
    foreach ($file in GetBackupFiles ([IO.Path]::GetFullPath($SetPath))) {
        if ($file.FullName -ne $hashPath -and -not $indexed.ContainsKey($file.FullName)) {
            throw "备份包包含未校验的文件：$($file.FullName)"
        }
    }
    return $indexed.Count
}
function StripJson($Node) {
    if ($null -eq $Node) { return }
    if ($Node -is [pscustomobject]) {
        foreach ($p in @($Node.PSObject.Properties)) {
            if ($p.Name -Match '(?i)password|passwd|secret|token|credential|authorization|api.?key') {
                $Node.PSObject.Properties.Remove($p.Name)
            } else { StripJson $p.Value }
        }
    } elseif ($Node -is [System.Array]) {
        foreach ($entry in $Node) { StripJson $entry }
    }
}
function SafeXml([string]$Path) {
    $xml = New-Object System.Xml.XmlDocument
    $xml.PreserveWhitespace = $true
    $xml.XmlResolver = $null
    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    try {
        $reader = [System.Xml.XmlReader]::Create($Path, $settings)
        try { $xml.Load($reader) } finally { $reader.Dispose() }
    } catch { throw "无法安全处理 XML 配置：$Path。请修复配置或关闭该备份项后重试。" }

    $privateName = '^(?i:username|password|passwd|passphrase|secret|token|credential|authorization|api[_-]?key)$'
    foreach ($element in $xml.SelectNodes('//*')) {
        if ($element.LocalName -match $privateName) { $element.InnerText = '__REENTER__' }
        foreach ($attribute in $element.Attributes) {
            if ($attribute.LocalName -match $privateName) { $attribute.Value = '__REENTER__' }
        }
    }
    if ($xml.FirstChild -is [System.Xml.XmlDeclaration]) { $xml.FirstChild.Encoding = 'utf-8' }
    return $xml.OuterXml
}
function SafeContent([string]$Path,[string]$Transform) {
    if ($Transform -eq "Xml") { return SafeXml $Path }
    if ($Transform -eq "Git") {
        try { $c = [IO.File]::ReadAllText($Path,[Text.UTF8Encoding]::new($false,$true)) }
        catch [Text.DecoderFallbackException] { $c = [IO.File]::ReadAllText($Path,[Text.Encoding]::Default) }
    } else {
        $encoding = if ($Transform -eq "Text") { "Default" } else { "UTF8" }
        $c = Get-Content -LiteralPath $Path -Raw -Encoding $encoding
    }
    if ($null -eq $c) { $c = "" }
    if ($Transform -eq "Json" -or $Transform -eq "Jsonc") {
        if ($Transform -eq "Jsonc") {
            # Windows Terminal also accepts comments and trailing commas.
            $c = [regex]::Replace($c, '"(?:\\.|[^"\\])*"|//[^\r\n]*|/\*[\s\S]*?\*/', {
                param($match)
                if ($match.Value.StartsWith('"')) { return $match.Value }
                return ' '
            })
            $c = [regex]::Replace($c, '"(?:\\.|[^"\\])*"|,(?=\s*[\]}])', {
                param($match)
                if ($match.Value.StartsWith('"')) { return $match.Value }
                return ''
            })
        }
        try {
            if (-not $c.TrimStart().StartsWith('{')) { throw "Expected a JSON object" }
            $o = ConvertFrom-Json -InputObject $c
            StripJson $o
            return (ConvertTo-Json -InputObject $o -Depth 100)
        } catch { throw "无法安全处理 JSON 配置：$Path。请修复配置或关闭该备份项后重试。" }
    }
    if ($Transform -eq "Git") {
        $lines = foreach ($line in ($c -split "`r?`n")) {
            if ($line -Match '(?i)^\s*[\w.-]*(?:extraheader|authorization|password|token|secret)[\w.-]*\s*=') { continue }
            $line -replace '(?i)(https?://)[^/@"\s]+@','$1'
        }
        $c = $lines -join [Environment]::NewLine
    } elseif ($Transform -eq "Toml") {
        $c = [regex]::Replace($c, '(?im)((?:^|[,{])\s*["'']?[\w-]*(?:password|passwd|passphrase|secret|token|authorization|api[_-]?key)[\w-]*["'']?\s*=\s*)(?:"""[\s\S]*?"""|''''''[\s\S]*?''''''|"(?:\\.|[^"\\])*"|''[^'']*'')', '$1"__REENTER__"')
    } else {
        $c = [regex]::Replace($c,'(?im)^(\s*[^#\r\n]*(?:password|passwd|secret|token|api[_-]?key)\s*[:=]\s*)["''][^"'']*["'']','$1"__REENTER__"')
        $c = [regex]::Replace($c,'(?i)(Bearer\s+)[A-Za-z0-9._\-]+','$1__REENTER__')
    }
    return $c
}
function GetJdkVersion([string]$Name,[string]$Path) {
    $probe = [Diagnostics.Process]::new()
    try {
        $probe.StartInfo.FileName = $Path
        $probe.StartInfo.Arguments = '-version'
        $probe.StartInfo.UseShellExecute = $false
        $probe.StartInfo.CreateNoWindow = $true
        $probe.StartInfo.RedirectStandardOutput = $true
        $probe.StartInfo.RedirectStandardError = $true
        foreach ($option in 'JAVA_TOOL_OPTIONS','JDK_JAVA_OPTIONS','_JAVA_OPTIONS') {
            $probe.StartInfo.EnvironmentVariables.Remove($option)
        }
        if (-not $probe.Start()) { return }
        $stdout = $probe.StandardOutput.ReadToEndAsync()
        $stderr = $probe.StandardError.ReadToEndAsync()
        if (-not $probe.WaitForExit(5000)) { $probe.Kill(); return }
        if ($probe.ExitCode -ne 0) { return }
        $output = $stdout.GetAwaiter().GetResult() + "`n" + $stderr.GetAwaiter().GetResult()
        if ($Name -eq 'java') {
            if ($output -match '(?m)^(?:openjdk|java)[ \t]+version[ \t]+"([0-9][0-9A-Za-z._+-]*)"') { return $Matches[1] }
        } elseif ($output -match '(?m)^javac[ \t]+([0-9][0-9A-Za-z._+-]*)[ \t]*\r?$') {
            return $Matches[1]
        }
    } catch {
        # An unavailable version must not block the rest of the backup.
        return
    } finally { $probe.Dispose() }
}
function GeneratedData([string]$Module,[string]$Item) {
    if ($Module -eq "jdk") {
        $captureVersions = $Item -eq 'inventory'
        $cmds = @(foreach ($n in 'java','javac','jshell','mvn','git','pwsh') {
            $isJdkVersionCommand = $n -in 'java','javac'
            $command = if ($isJdkVersionCommand) {
                Get-Command "$n.exe" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            } else { Get-Command $n -ErrorAction SilentlyContinue | Select-Object -First 1 }
            if (-not $command) { continue }
            $entry = @{name=$n;path=$command.Source}
            if ($captureVersions -and $isJdkVersionCommand) { $entry.version = GetJdkVersion $n $command.Source }
            [pscustomobject]$entry
        })
        $data = @{
            capturedAt=(Get-Date).ToString("o"); javaHome=$env:JAVA_HOME
            pathJavaEntries=@($env:PATH -split ';' | Where-Object { $_ -Match '(?i)java|jdk' })
            commands=$cmds
        }
        if ($captureVersions -and $env:JAVA_HOME) {
            $data.javaHomeCommands = @(foreach ($n in 'java','javac') {
                $path = "$env:JAVA_HOME\bin\$n.exe"
                if (-not [IO.File]::Exists($path)) { continue }
                $existing = $cmds | Where-Object { $_.name -eq $n -and $_.path -eq $path } | Select-Object -First 1
                $version = if ($existing) { $existing.version } else { GetJdkVersion $n $path }
                [pscustomobject]@{name=$n;path=$path;version=$version}
            })
        }
        return [pscustomobject]$data
    }
    return [pscustomobject]@{
        capturedAt=(Get-Date).ToString("o"); version=$PSVersionTable.PSVersion.ToString()
        edition=$PSVersionTable.PSEdition; profile=$PROFILE
        modules=@(Get-Module -ListAvailable | Select-Object Name,Version,Path -Unique)
    }
}
function CopyToPayload($Spec,[string]$Dest) {
    if ($Spec.Kind -eq "Generated") {
        New-Item -ItemType Directory -Path $Dest -Force | Out-Null
        $name = if ($Spec.Module -eq "jdk") { "jdk-inventory.json" } else { "powershell-inventory.json" }
        $f = Join-Path $Dest $name
        (GeneratedData $Spec.Module $Spec.Item) | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $f -Encoding UTF8
        return $f
    }
    if ($Spec.Kind -eq "Directory") {
        $sourceRoot = [IO.Path]::GetFullPath($Spec.Path).TrimEnd('\') + '\'
        if (([IO.Path]::GetFullPath($Dest).TrimEnd('\') + '\').StartsWith($sourceRoot,[StringComparison]::OrdinalIgnoreCase)) {
            throw "备份目录不能放在待备份目录内：$($Spec.Path)"
        }
        New-Item -ItemType Directory -Path $Dest -Force | Out-Null
        $excludedFiles = $privateFiles
        $excludedDirs = $privateDirectories
        if ($Spec.Module -like 'custom_*') {
            $excludedFiles = GetCustomFileExclusions
            $excludedDirs = GetCustomDirectoryExclusions
        }
        & robocopy $Spec.Path $Dest /E /COPY:DAT /R:1 /W:1 /XJ /NFL /NDL /NJH /NJS /XF @excludedFiles /XD @excludedDirs | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "Robocopy 失败，退出码 $LASTEXITCODE" }
        if ($Spec.Module -like 'custom_*' -and -not (Get-ChildItem -LiteralPath $Dest -File -Force -Recurse | Select-Object -First 1)) {
            throw "所选目录为空或仅包含已排除的内容，请重新选择配置目录。"
        }
        return $Dest
    }
    New-Item -ItemType Directory -Path $Dest -Force | Out-Null
    $f = Join-Path $Dest (Split-Path -Leaf $Spec.Path)
    if ($Spec.Transform -eq "None") { Copy-Item -LiteralPath $Spec.Path -Destination $f -Force }
    else { SafeContent $Spec.Path $Spec.Transform | Set-Content -LiteralPath $f -Encoding UTF8 }
    return $f
}
function Backup([switch]$OneClick,[string]$ConfigJson) {
    if ($Mode -eq 'Package') { Write-Progress -Activity '生成迁移包' -Status '正在备份配置' }
    if ($PSBoundParameters.ContainsKey('ConfigJson')) { ReadMigrationConfig -Json $ConfigJson } else { ReadMigrationConfig }
    $root = BackupRoot
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    $setName = "DeskPortBackup_{0}" -f (Get-Date -Format "yyyyMMdd_HHmmss_fff")
    $set = Join-Path $root $setName
    New-Item -ItemType Directory -Path $set | Out-Null
    $records = New-Object 'System.Collections.Generic.List[object]'
    $counts = @{}
    foreach ($s in @(GetSpecs -RequireCustom)) {
        if (-not (Enabled $s.Module $s.Item "backup")) { continue }
        $k = "$($s.Module)|$($s.Item)"
        if (-not $counts.ContainsKey($k)) { $counts[$k] = 0 }
        $n = $counts[$k]; $counts[$k] = $n + 1
        $rel = "payload\$($s.Module)\$($s.Item)\entry$n"
        try {
            $written = CopyToPayload $s (Join-Path $set $rel)
            $payloadRel = if ($s.Kind -eq "File") { "$rel\$([IO.Path]::GetFileName($written))" } else { $rel }
            $records.Add([pscustomobject]@{
                module=$s.Module; item=$s.Item; entryIndex=$n; portablePath=$(if ($s.PortablePath) { $s.PortablePath } else { Portable $s.Path })
                kind=$s.Kind; payloadRelative=$payloadRel.Replace('\','/')
                canRestore=$s.CanRestore
            }) | Out-Null
            Log "已备份 $($s.Module)/$($s.Item)"
        } catch {
            throw "备份失败 $($s.Module)/$($s.Item)：$($_.Exception.Message)。未完成目录：$set"
        }
    }
    if ($records.Count -eq 0) { throw "没有找到已启用的备份项。" }
    $manifest = [pscustomobject]@{
        formatVersion="2.0"; createdAt=(Get-Date).ToString("o")
        sourceComputer=$env:COMPUTERNAME; backupSet=$setName; items=$records.ToArray()
    }
    $manifest | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath (Join-Path $set "manifest.json") -Encoding UTF8
    if ($Mode -eq 'Package') { Write-Progress -Activity '生成迁移包' -Status '正在校验备份' }
    $set = [IO.Path]::GetFullPath($set)
    $hashes = @(foreach ($f in GetBackupFiles $set) {
        [pscustomobject]@{file=$f.FullName.Substring($set.Length + 1);sha256=(Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash}
    })
    $pendingHash = Join-Path $set "sha256.pending"
    $hashes | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $pendingHash -Encoding UTF8
    if ($OneClick) {
        $checked = TestBackupSet $set "sha256.pending"
        Write-Host "SHA-256 校验通过：$checked 个文件。" -ForegroundColor Green
    }
    [IO.File]::Move($pendingHash,(Join-Path $set "sha256.json"))
    Log "备份完成：$set"
    if ($Mode -eq 'Package') { return $set }
    if ($OneClick) { Write-Host "请将整个工具文件夹复制到新电脑，然后双击「程序文件\高级工具\一键恢复.cmd」。" }
}
function GetRestoreEntries($Row,[switch]$CreateSnapshot) {
    $isDirectory = $Row.kind -eq 'Directory'
    $entries = if ($isDirectory) {
        Get-Item -LiteralPath $Row.payload -Force
        GetBackupFiles $Row.payload -IncludeDirectories -ExcludePrivate
    } else { Get-Item -LiteralPath $Row.payload -Force }
    foreach ($entry in $entries) {
        $target = $Row.target
        try {
            $relative = if ($isDirectory -and $entry.FullName -ne $Row.payload) {
                $entry.FullName.Substring($Row.payload.TrimEnd('\').Length + 1)
            }
            if ($relative) { $target = ResolveContainedPath $Row.target $relative }
            if ($entry.PSIsContainer) {
                [pscustomobject]@{target=$target;isDirectory=$true}
                continue
            }
            $hash = (Get-FileHash -LiteralPath $entry.FullName -Algorithm SHA256).Hash
            $existed = Test-Path -LiteralPath $target -PathType Leaf
            $originalHash = if ($existed) { (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash }
            if ($hash -eq $originalHash) {
                [pscustomobject]@{target=$target;unchanged=$true}
                continue
            }
            $snapshot = if ($CreateSnapshot) {
                if ($relative) { ResolveContainedPath $Row.preTarget $relative } else { $Row.preTarget }
            }
            if ($existed -and $CreateSnapshot) {
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $snapshot))
                Copy-Item -LiteralPath $target -Destination $snapshot -Force
                if ((Get-FileHash -LiteralPath $snapshot -Algorithm SHA256).Hash -ne $originalHash) {
                    throw "恢复前快照内容已变化：$target"
                }
            }
            [pscustomobject]@{source=$entry.FullName;target=$target;undo=[pscustomobject]@{
                target=$target;snapshot=$snapshot;existed=$existed;hash=$hash;originalHash=$originalHash
            }}
        } catch {
            [pscustomobject]@{target=$target;isDirectory=$entry.PSIsContainer;error=$_.Exception.Message}
        }
    }
}
function SaveRollbackManifest([string]$Root,$Entries) {
    New-Item -ItemType Directory -Path $Root -Force | Out-Null
    $manifest = Join-Path $Root 'rollback.json'
    $temporary = Join-Path $Root ('.rollback-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        ConvertTo-Json -InputObject $Entries -Depth 6 | Set-Content -LiteralPath $temporary -Encoding UTF8
        if (Test-Path -LiteralPath $manifest -PathType Leaf) {
            [IO.File]::Replace($temporary,$manifest,[NullString]::Value)
        } else {
            Copy-Item -LiteralPath (Join-Path $Base 'RollbackRestore.ps1') -Destination $Root -Force
            Set-Content -LiteralPath (Join-Path $Root '一键回滚.cmd') -Value '@powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0RollbackRestore.ps1" -Gui' -Encoding Default
            [IO.File]::Move($temporary,$manifest)
        }
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    }
}
function CopyRestoreFile($Entry) {
    $directory = Split-Path -Parent $Entry.target
    [void][IO.Directory]::CreateDirectory($directory)
    $temporary = Join-Path $directory ('.DeskPort-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        Copy-Item -LiteralPath $Entry.source -Destination $temporary -Force
        if ([IO.DriveInfo]::new([IO.Path]::GetPathRoot($Entry.source)).DriveType -eq 'CDRom') {
            (Get-Item -LiteralPath $temporary -Force).IsReadOnly = $false
        }
        if ((Get-FileHash -LiteralPath $temporary -Algorithm SHA256).Hash -ne $Entry.undo.hash) {
            throw '待恢复文件的内容校验失败。'
        }
        $current = if (Test-Path -LiteralPath $Entry.target -PathType Leaf) {
            (Get-FileHash -LiteralPath $Entry.target -Algorithm SHA256).Hash
        }
        if ($current -ne $Entry.undo.originalHash) { throw '目标文件在恢复期间已变化。' }
        if ($Entry.undo.existed) { [IO.File]::Replace($temporary,$Entry.target,[NullString]::Value) }
        else { [IO.File]::Move($temporary,$Entry.target) }
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    }
}
function GetBackupDisplayTime($Manifest,[string]$SetPath) {
    $createdAt = [DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse([string]$Manifest.createdAt,[ref]$createdAt)) {
        return $createdAt.ToString('yyyy-MM-dd HH:mm:ss zzz')
    }
    return (Split-Path -Leaf $SetPath)
}
function GetMigrationPackageSummary([string]$SetPath) {
    $manifest = Get-Content -LiteralPath (Join-Path $SetPath 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $createdAt = GetBackupDisplayTime $manifest $SetPath
    $modules = @($manifest.items.module | Sort-Object -Unique | ForEach-Object { GetMigrationModuleLabel $_ })
    return "备份时间：$createdAt`r`n包含模块：$($modules -join '、')"
}
function GetJdkBackupDetails($Manifest,[string]$SetPath) {
    $record = $Manifest.items | Where-Object {
        $_.module -eq 'jdk' -and $_.kind -eq 'Generated' -and $_.item -in 'inventory','environment'
    } | Sort-Object item -Descending | Select-Object -First 1
    if (-not $record) { return }
    try {
        if ($record.payloadRelative -notmatch '^payload[\\/]jdk[\\/]') { throw '无效的 JDK 清单路径。' }
        $path = ResolveContainedPath $SetPath ($record.payloadRelative + '/jdk-inventory.json')
        $inventory = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($inventory -isnot [pscustomobject]) { throw 'JDK 清单格式无效。' }
        $javaHome = if ($inventory.javaHome) { $inventory.javaHome } else { '未设置' }
        $lines = @('旧电脑 JDK 清单', "JAVA_HOME：$javaHome")
        $lines += @(foreach ($source in 'PATH','JAVA_HOME') {
            $commands = if ($source -eq 'PATH') { $inventory.commands } else { $inventory.javaHomeCommands }
            foreach ($command in $commands | Where-Object name -in 'java','javac') {
                $version = if ($command.version) { $command.version } else { '版本未记录' }
                "$source $($command.name)：$version  $($command.path)"
            }
        })
        return ($lines -join "`r`n")
    } catch {
        return "无法显示旧电脑 JDK 清单：$($_.Exception.Message)"
    }
}
function GetPowerShellBackupDetails($Manifest,[string]$SetPath) {
    $record = $Manifest.items | Where-Object {
        $_.module -eq 'powershell' -and $_.kind -eq 'Generated' -and $_.item -eq 'inventory'
    } | Select-Object -First 1
    if (-not $record) { return }
    try {
        if ($record.payloadRelative -notmatch '^payload[\\/]powershell[\\/]') { throw '无效的 PowerShell 清单路径。' }
        $path = ResolveContainedPath $SetPath ($record.payloadRelative + '/powershell-inventory.json')
        $inventory = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($inventory -isnot [pscustomobject]) { throw 'PowerShell 清单格式无效。' }
        $lines = @('旧电脑 PowerShell 清单', "版本：$($inventory.version) $($inventory.edition)", "配置文件：$($inventory.profile)", '模块：')
        $lines += @(foreach ($module in $inventory.modules) {
            if (-not $module) { continue }
            $version = $module.Version
            if ($version -is [pscustomobject]) {
                $version = ($version.Major,$version.Minor,$version.Build,$version.Revision |
                    Where-Object { $null -ne $_ -and $_ -ge 0 }) -join '.'
            }
            "$($module.Name) $version  $($module.Path)"
        })
        return ($lines -join "`r`n")
    } catch {
        return "无法显示旧电脑 PowerShell 清单：$($_.Exception.Message)"
    }
}
function Restore([string]$SetPath,[switch]$OneClick,$Owner) {
    $script:RestoreResultShown = $false
    ReadMigrationConfig
    if ($OneClick -and -not $SetPath) {
        $backupRoot = BackupRoot
        $sets = @(Get-ChildItem -LiteralPath $backupRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object Name -Match '^(DeskPortBackup|OfficeBackup)_\d{8}_\d{6}_\d{3}$')
        $latest = $sets | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'sha256.json') -PathType Leaf } |
            Sort-Object { $_.Name.Split('_',2)[1] } -Descending | Select-Object -First 1
        if (-not $latest) {
            $pending = Get-ChildItem -LiteralPath $backupRoot -Directory -Filter '.incomplete-*' -ErrorAction SilentlyContinue |
                Select-Object -First 1
            if ($sets.Count -or $pending) { throw "只找到未完成的备份。请在旧电脑确认显示「备份完成」后，再复制整个工具文件夹到新电脑。" }
            throw "未找到一键备份包。请从旧电脑复制包含 transfer 目录的工具文件夹。"
        }
        $SetPath = $latest.FullName
    }
    if (-not $SetPath) {
        $sets = @(Get-ChildItem -LiteralPath (BackupRoot) -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notlike '.incomplete-*' -and (Test-Path -LiteralPath (Join-Path $_.FullName "manifest.json")) -and
                (Test-Path -LiteralPath (Join-Path $_.FullName "sha256.json") -PathType Leaf) } |
            Sort-Object LastWriteTime -Descending)
        if ($sets.Count -eq 0) { throw "没有找到备份包。" }
        for ($i=0; $i -lt $sets.Count; $i++) { Write-Host "[$($i+1)] $($sets[$i].Name)" }
        $choice = Read-Host "输入序号，回车使用最新备份"
        if ([string]::IsNullOrWhiteSpace($choice)) { $SetPath=$sets[0].FullName }
        else {
            $num=0
            if (-not [int]::TryParse($choice,[ref]$num) -or $num -lt 1 -or $num -gt $sets.Count) { throw "序号无效" }
            $SetPath=$sets[$num-1].FullName
        }
    }
    if ((Split-Path ([IO.Path]::GetFullPath($SetPath).TrimEnd('\')) -Leaf) -like '.incomplete-*') {
        throw "不能恢复未完成的备份。"
    }
    Write-Host "使用备份：$SetPath"
    $installResults = @()
    do {
        $checked = TestBackupSet $SetPath
        Write-Host "SHA-256 校验通过：$checked 个文件。" -ForegroundColor Green
        $manifest = Get-Content -LiteralPath (Join-Path $SetPath "manifest.json") -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($manifest.formatVersion -ne "2.0") { throw "不支持的备份格式：$($manifest.formatVersion)" }
        $jdkDetails = GetJdkBackupDetails $manifest $SetPath
        $powerShellDetails = GetPowerShellBackupDetails $manifest $SetPath
        if (-not $Gui) {
            if ($jdkDetails) { Write-Host $jdkDetails }
            if ($powerShellDetails) { Write-Host $powerShellDetails }
        }
        $selected = @($manifest.items | Where-Object { $_.canRestore -and (Enabled $_.module $_.item "restore") })
        if ($selected.Count -eq 0) {
            if (-not ($jdkDetails -or $powerShellDetails)) {
                if ($OneClick -or $Gui) { throw "所选备份中没有已启用的可恢复项目。" }
                Write-Host "当前配置没有启用任何可恢复项目。"
                return
            }
            if (-not $Gui) { return }
        }
        $candidates = foreach ($r in $selected) {
            if ($r.payloadRelative -notmatch '^payload[\\/]') { throw "无效的备份内容路径：$($r.payloadRelative)" }
            $payload = ResolveContainedPath $SetPath $r.payloadRelative
            $pathType = switch ($r.kind) {
                "Directory" { "Container" }
                "File" { "Leaf" }
                default { throw "不支持的恢复项目类型：$($r.kind)" }
            }
            if (-not (Test-Path -LiteralPath $payload -PathType $pathType)) { throw "备份内容缺失或类型错误：$payload" }
            [pscustomobject]@{record=$r;payload=$payload;pathType=$pathType}
        }
        if ($OneClick -and $selected.Count) {
            . (Join-Path $Base 'MigrationTargets.ps1')
            $apps = GetMigrationTargets
        }
        $createSnapshot = $OneClick -or $Gui -or [bool](Prop (Prop $script:Cfg "global") "createPreRestoreBackup" $true)
        if ($createSnapshot) {
            $pre = ResolveContainedPath $env:LOCALAPPDATA ("DeskPort\pre-restore\{0}_{1}" -f (Get-Date -Format "yyyyMMdd_HHmmss"), [Guid]::NewGuid().ToString("N"))
        }
        $report = @()
        if ($selected.module -contains 'notepadpp') { $nppInstall = GetNppInstall }
        $plan = @(foreach ($candidate in $candidates) {
            $r = $candidate.record
            $target = $null
            try {
                if ($r.module -eq 'notepadpp') {
                    $target = GetNppRestorePath $r $nppInstall
                    if (-not $target) {
                        $reason = if ($nppInstall) { 'Notepad++ 插件架构与目标程序不一致。' } else { '未检测到 Notepad++。' }
                        Write-Host "跳过 $($r.portablePath)：$reason" -ForegroundColor Yellow
                        $report += [pscustomobject]@{module=$r.module;item=$r.item;status='skipped';reason=$reason;missingSoftware=(-not $nppInstall)}
                        continue
                    }
                } elseif ($r.module -match '^custom_[a-f0-9]{32}$') {
                    $setting = (Prop $script:Cfg.modules $r.module).items.settings
                    if ($r.item -ne 'settings' -or $r.kind -ne $setting.kind -or $r.portablePath -ne $setting.path) {
                        throw [IO.IOException]::new('自定义项目与配置清单不一致。')
                    }
                    $target = ResolveCustomSetting $setting.path $setting.kind
                    if ($r.kind -eq 'Directory') {
                        $blockedFiles = GetCustomFileExclusions
                        $blockedDirs = GetCustomDirectoryExclusions
                        foreach ($child in GetBackupFiles $candidate.payload -IncludeDirectories) {
                            if (($child.PSIsContainer -and $child.Name -in $blockedDirs) -or
                                (-not $child.PSIsContainer -and ($blockedFiles | Where-Object { $child.Name -like $_ }))) {
                                throw [IO.IOException]::new('自定义目录含有应排除的内容，已跳过。')
                            }
                        }
                    }
                } elseif ($OneClick) {
                    $match = MatchMigrationTarget $r $apps
                    if ($match.manualImport) {
                        $report += [pscustomobject]@{module=$r.module;item=$r.item;status='manualImport';importPayload=$candidate.payload;reason='跨版本主设置需通过 IDEA 自带的导入功能迁移基础设置。'}
                        continue
                    }
                    if ($match.reason) {
                        Write-Host "跳过 $($r.module)/$($r.item)：$($match.reason)" -ForegroundColor Yellow
                        $report += [pscustomobject]@{module=$r.module;item=$r.item;target=$null;status="skipped";reason=$match.reason;missingSoftware=$match.missingSoftware}
                        continue
                    }
                    $target = ExpandPortable $match.portablePath
                } else {
                    $target = ExpandPortable $r.portablePath
                }
                if (Test-Path -LiteralPath $target) {
                    if (-not (Test-Path -LiteralPath $target -PathType $candidate.pathType)) {
                        throw [IO.IOException]::new("恢复目标类型不匹配：$target")
                    }
                    if ($r.kind -eq "Directory") { GetBackupFiles $target | Out-Null }
                }
            } catch [IO.IOException] {
                $reason = $_.Exception.Message
                Write-Host "跳过 $($r.module)/$($r.item)：$reason" -ForegroundColor Yellow
                $report += [pscustomobject]@{module=$r.module;item=$r.item;target=$target;status='skipped';reason=$reason}
                continue
            }
            $preTarget = if ($createSnapshot) { ResolveContainedPath $pre "$($r.module)\$($r.item)\entry$($r.entryIndex)" }
            [pscustomobject]@{module=$r.module;item=$r.item;kind=$r.kind;target=$target;payload=$candidate.payload;preTarget=$preTarget}
        })
        if ($OneClick) {
            $plan = @(foreach ($group in $plan | Group-Object target) {
                if ($group.Count -eq 1) { $group.Group[0]; continue }
                Write-Host "跳过重复的恢复目标：$($group.Name)" -ForegroundColor Yellow
                foreach ($r in $group.Group) {
                    $report += [pscustomobject]@{module=$r.module;item=$r.item;target=$r.target;status="skipped";reason="多个备份项匹配同一目标。"}
                }
            })
        }
        if ($plan.Count) {
            Write-Host "以下项目将被恢复：" -ForegroundColor Cyan
            $plan | Select-Object module,item,kind,target | Format-Table -AutoSize -Wrap
            if ($createSnapshot) { Write-Host "恢复前快照：$pre" }
        }
        if ($Gui) {
            $backupLabel = GetBackupDisplayTime $manifest $SetPath
            $preview = ConfirmMigrationRestore $plan $report $backupLabel $jdkDetails $powerShellDetails $installResults $manifest.sourceComputer $Owner
            if ($preview.decision -eq 'Retry') {
                $installResults = $preview.installResults
                ReadMigrationConfig
            } elseif ($preview.decision -ne 'OK') { return }
        } else {
            $confirm = Read-Host "输入 RESTORE 才继续"
            if ($confirm -cne 'RESTORE') { Write-Host '已取消恢复。'; return }
        }
    } while ($Gui -and $preview.decision -eq 'Retry')
    $undo = @()
    foreach ($r in $plan) {
        $target = $r.target
        $rowResult = [pscustomobject]@{
            module=$r.module;item=$r.item;target=$target;status='restored'
            filesRestored=0;filesUnchanged=0;filesFailed=0;error=$null
        }
        try {
            $entries = @(GetRestoreEntries $r -CreateSnapshot:$createSnapshot)
            $pending = @($entries | Where-Object undo | ForEach-Object undo)
            if ($createSnapshot -and $pending.Count) {
                # Record the intended hashes before writing so interruption remains recoverable.
                SaveRollbackManifest $pre ($undo + $pending)
            }
            $written = New-Object 'System.Collections.Generic.List[object]'
            $errors = New-Object 'System.Collections.Generic.List[string]'
            foreach ($entry in $entries) {
                try {
                    if ($entry.error) { throw $entry.error }
                    if ($entry.unchanged) { $rowResult.filesUnchanged++; continue }
                    if ($entry.isDirectory) { [void][IO.Directory]::CreateDirectory($entry.target) }
                    else { CopyRestoreFile $entry; $written.Add($entry.undo) }
                } catch {
                    if (-not $entry.isDirectory) { $rowResult.filesFailed++ }
                    $errors.Add("$($entry.target)：$($_.Exception.Message)")
                }
            }
            $rowResult.filesRestored = $written.Count
            if ($createSnapshot) {
                $undo += $written.ToArray()
                if ($pending.Count -ne $written.Count) { SaveRollbackManifest $pre $undo }
            }
            if ($errors.Count) { throw ($errors -join [Environment]::NewLine) }
        } catch {
            $rowResult.status = 'failed'
            $rowResult.error = $_.Exception.Message
        }
        try {
            if ($rowResult.error) { Log "恢复失败 $($r.module)/$($r.item)：$($rowResult.error)" "ERROR" }
            else { Log "已恢复 $($r.module)/$($r.item)" }
        } catch {
            Write-Warning "无法写入恢复日志：$($_.Exception.Message)"
        }
        $report += $rowResult
    }
    $reportDir = $null
    $reportError = $null
    try {
        $destination = Join-Path (GetDeskPortReportRoot) 'reports'
        New-Item -ItemType Directory -Path $destination -Force | Out-Null
        ConvertTo-Json -InputObject $report -Depth 10 | Set-Content -LiteralPath (Join-Path $destination ("restore_{0}.json" -f (Get-Date -Format "yyyyMMdd_HHmmss_fff"))) -Encoding UTF8
        $reportDir = $destination
    } catch { $reportError = "无法保存恢复报告：$($_.Exception.Message)" }
    $rollbackRoot = if ($undo.Count) { $pre }
    if ($Gui) {
        ShowMigrationResult $report $reportDir $rollbackRoot $reportError $Owner
        $script:RestoreResultShown = $true
    }
    $failed = @($report | Where-Object status -eq "failed").Count
    if ($reportError) {
        if ($rollbackRoot) { Write-Host "撤销入口：$(Join-Path $rollbackRoot '一键回滚.cmd')" }
        if ($failed) { throw "有 $failed 项恢复失败。$reportError" }
        throw $reportError
    }
    if ($failed) { throw "有 $failed 项恢复失败。请查看报告：$reportDir" }
    $skipped = @($report | Where-Object status -eq "skipped").Count
    Write-Host "恢复 $($plan.Count) 项，跳过 $skipped 项。报告目录：$reportDir" -ForegroundColor Green
}
function Scan {
    ReadMigrationConfig
    $rows = foreach ($s in @(GetSpecs)) {
        [pscustomobject]@{Module=$s.Module;Item=$s.Item;Kind=$s.Kind;Backup=(Enabled $s.Module $s.Item "backup");Restore=(Enabled $s.Module $s.Item "restore");Path=$s.Path}
    }
    if ($rows) { $rows | Format-Table -AutoSize -Wrap } else { Write-Host "未发现配置项目。" }
}
function Verify([string]$SetPath) {
    ReadMigrationConfig
    foreach ($n in @("winget","git","java","javac","mvn","pwsh","powershell")) {
        $c = Get-Command $n -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($c) { Write-Host "[OK] $n -> $($c.Source)" -ForegroundColor Green }
        else { Write-Host "[--] $n 未找到" -ForegroundColor Yellow }
    }
    Write-Host "JAVA_HOME=$env:JAVA_HOME"
    Write-Host "MAVEN_HOME=$env:MAVEN_HOME"
    if (-not $SetPath) {
        $latest = Get-ChildItem -LiteralPath (BackupRoot) -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notlike '.incomplete-*' -and (Test-Path -LiteralPath (Join-Path $_.FullName "manifest.json")) } |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($latest) { $SetPath = $latest.FullName }
    }
    if ($SetPath) {
        Write-Host "校验备份：$SetPath"
        $checked = TestBackupSet $SetPath
        Write-Host "SHA-256 校验通过：$checked 个文件。" -ForegroundColor Green
    }
}
function GetEnabledSoftwarePackages {
    $config = Get-Content -LiteralPath $SoftwarePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $config.packages | Where-Object { $_.enabled -is [bool] -and $_.enabled }
}
function GetMissingSoftwarePackages($Rows) {
    $missing = @($Rows | Where-Object missingSoftware | Select-Object -ExpandProperty module -Unique)
    if (-not $missing.Count) { return }
    $modules = @{
        'Git.Git'='git'; 'Microsoft.PowerShell'='powershell'; 'Microsoft.WindowsTerminal'='windowsTerminal'
        'DBeaver.DBeaver'='dbeaver'; 'JetBrains.IntelliJIDEA.Community'='idea'; 'Apache.Maven'='maven'
    }
    GetEnabledSoftwarePackages | Where-Object { $_.id -and $modules[$_.id] -in $missing }
}
function InstallSelected([switch]$OneClick,$Packages) {
    if (-not $OneClick) { ReadMigrationConfig }
    $pkgs = if ($PSBoundParameters.ContainsKey('Packages')) { @($Packages) } else { @(GetEnabledSoftwarePackages) }
    if (-not $pkgs.Count) {
        if (-not $OneClick) { Write-Host "没有启用软件包。请先编辑 config\software.json。" }
        return
    }
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "未找到 winget，请更新 App Installer。" }
    $options = @()
    if ($OneClick) { $options += '--silent', '--disable-interactivity', '--no-upgrade' }
    foreach ($p in $pkgs) {
        $errorMessage = $null
        try {
            Log "安装 $($p.name) [$($p.id)]"
            & winget install --id $p.id --exact --source winget --accept-package-agreements --accept-source-agreements @options | Out-Host
            if (-not $OneClick -and $LASTEXITCODE -ne 0) { Log "安装退出码 $LASTEXITCODE：$($p.id)" "WARN" }
            # WinGet can report that an already installed version was kept by --no-upgrade.
            if ($OneClick -and $LASTEXITCODE -notin 0, 0x8A15002B, 0x8A15010D) {
                $errorMessage = "退出码 $LASTEXITCODE（$($p.id)）"
            }
        } catch {
            if (-not $OneClick) { throw }
            $errorMessage = $_.Exception.Message
        }
        if ($OneClick) { [pscustomobject]@{name=$p.name;error=$errorMessage} }
    }
}
function EditMigrationSettings([switch]$PackageMode) {
    $originalHash = (Get-FileHash -LiteralPath $ConfigPath -Algorithm SHA256).Hash
    ReadMigrationConfig
    InitializeMigrationUI
    . (Join-Path $Base 'MigrationSettings.ps1')
    if ($PackageMode) {
        ShowDeskPortWorkspace $script:Cfg $ConfigPath $originalHash (Join-Path $Base 'DeskPort.ps1')
        return
    }
    if (ShowDeskPortScope $script:Cfg) {
        [void](SaveMigrationSettings $script:Cfg $ConfigPath $originalHash)
    }
}
function Menu {
    while ($true) {
        Clear-Host
        Write-Host "==========================================" -ForegroundColor Cyan
        Write-Host "       DeskPort - Windows 11" -ForegroundColor Cyan
        Write-Host "==========================================" -ForegroundColor Cyan
        Write-Host "迁移配置：$ConfigPath"
        Write-Host "1. 扫描当前环境"
        Write-Host "2. 备份已启用的配置项"
        Write-Host "3. 恢复已启用的配置项"
        Write-Host "4. 安装 software.json 中启用的软件"
        Write-Host "5. 验证软件和备份"
        Write-Host "6. 打开迁移设置"
        Write-Host "7. 编辑软件安装清单"
        Write-Host "0. 退出"
        $c = Read-Host "请选择"
        try {
            switch ($c) {
                "1" { Scan; Read-Host "回车继续" | Out-Null }
                "2" { Backup; Read-Host "回车继续" | Out-Null }
                "3" { Restore ""; Read-Host "回车继续" | Out-Null }
                "4" { InstallSelected; Read-Host "回车继续" | Out-Null }
                "5" { Verify; Read-Host "回车继续" | Out-Null }
                "6" { EditMigrationSettings }
                "7" { Start-Process notepad.exe -ArgumentList "`"$SoftwarePath`"" }
                "0" { return }
                default { Write-Host "无效选项"; Start-Sleep 1 }
            }
        } catch {
            $message = $_.Exception.Message
            Write-Host $message -ForegroundColor Red
            if ($null -ne $script:Cfg) {
                try { Log $message "ERROR" } catch { Write-Warning "无法写入日志：$($_.Exception.Message)" }
            }
            Read-Host "回车继续" | Out-Null
        }
    }
}
switch ($Mode) {
    "Menu" { Menu }
    "Scan" { Scan }
    "Backup" { Backup }
    "Restore" { Restore $BackupSet }
    "Verify" { Verify $BackupSet }
    "Install" { InstallSelected }
    "Export" { Backup -OneClick }
    "Package" {
        try {
            if (-not $PSBoundParameters.ContainsKey('PackageConfigJson')) {
                $PackageConfigJson = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8
            }
            if ($PSBoundParameters.ContainsKey('BackupSet')) {
                # Forward the completed backup, even if the live files have changed since then.
                $sourceSet = ResolveContainedPath (BackupRoot) $BackupSet
                if ($BackupSet -notmatch '^DeskPortBackup_\d{8}_\d{6}_\d{3}$') { throw '无法识别本次备份。' }
                TestBackupSet $sourceSet | Out-Null
            } else {
                $sourceSet = Backup -OneClick -ConfigJson $PackageConfigJson
            }
            $summary = GetMigrationPackageSummary $sourceSet
            $options = @{}
            if ($PSBoundParameters.ContainsKey('PortableRoot')) {
                if ([string]::IsNullOrWhiteSpace($PortableRoot)) { throw '请选择保存位置。' }
                if ($SingleFile -or $IsoImage) {
                    $options.SingleFileRoot = $PortableRoot
                    $options.IsoImage = $IsoImage
                }
                else { $options.PortableRoot = $PortableRoot }
            }
            & (Join-Path $Base 'BuildRestorePackage.ps1') -SetPath $sourceSet -ConfigJson $PackageConfigJson @options
            Write-Information -MessageData $summary -Tags 'DeskPort.PackageSummary'
            Write-Information -MessageData (Split-Path -Leaf $sourceSet) -Tags 'DeskPort.BackupSet'
            Write-Host $summary
        } finally { Write-Progress -Activity '生成迁移包' -Completed }
    }
    "Import" {
        try { Restore $BackupSet -OneClick } catch {
            if ($Gui -and -not $script:RestoreResultShown) { InitializeMigrationUI; [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, '恢复提示') }
            throw
        }
    }
    "Settings" { EditMigrationSettings }
    "Wizard" { try { $Gui = $true; EditMigrationSettings -PackageMode } catch { InitializeMigrationUI; [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, 'DeskPort'); exit 1 } }
}
