function GetMigrationTargets {
    $uninstallKeys = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    $installed = @(Get-ItemProperty -Path $uninstallKeys -ErrorAction SilentlyContinue | Where-Object DisplayName)
    $packages = @(Get-AppxPackage -ErrorAction SilentlyContinue)
    $programRoots = @($env:ProgramFiles, [Environment]::GetEnvironmentVariable('ProgramFiles(x86)'), (Join-Path $env:LOCALAPPDATA 'Programs')) |
        Where-Object { $_ } | Select-Object -Unique

    $ideaRoots = @(
        foreach ($app in $installed | Where-Object DisplayName -Match '^IntelliJ IDEA\b') {
            if ($app.InstallLocation) { $app.InstallLocation.Trim('"') }
            if ($app.DisplayIcon -match '^\s*"?(.+?\\bin\\idea(?:64)?\.exe)"?(?:,[-\d]+)?\s*$') {
                Split-Path (Split-Path $Matches[1] -Parent) -Parent
            }
        }
        foreach ($root in $programRoots) {
            Get-ChildItem -LiteralPath $root,(Join-Path $root 'JetBrains') -Directory -Filter 'IntelliJ IDEA*' -ErrorAction SilentlyContinue |
                Select-Object -ExpandProperty FullName
        }
        foreach ($cmd in Get-Command idea64.exe,idea.exe -CommandType Application -ErrorAction SilentlyContinue) {
            Split-Path (Split-Path $cmd.Source -Parent) -Parent
        }
    )
    $ideaDirectories = @(
        foreach ($root in $ideaRoots | Select-Object -Unique) {
            if (-not ((Test-Path -LiteralPath (Join-Path $root 'bin\idea64.exe') -PathType Leaf) -or
                (Test-Path -LiteralPath (Join-Path $root 'bin\idea.exe') -PathType Leaf))) { continue }
            try {
                $info = Get-Content -LiteralPath (Join-Path $root 'product-info.json') -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($info.dataDirectoryName -match '^(IntelliJIdea|IdeaIC|IdeaIU)\d[\w.-]*$') { $info.dataDirectoryName }
            } catch {
                Write-Verbose "无法读取 IDEA 安装信息：$root"
            }
        }
    )

    $menus = @([Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('CommonPrograms'))
    $desktops = @([Environment]::GetFolderPath('DesktopDirectory'), [Environment]::GetFolderPath('CommonDesktopDirectory'))
    $dbeaver = TestDBeaverInstalled $installed $packages (@($programRoots) + $env:LOCALAPPDATA) $menus $desktops
    return @{
        dbeaver = $dbeaver
        idea = @($ideaDirectories | Select-Object -Unique)
        codex = [bool](Get-Command codex -CommandType Application,ExternalScript -ErrorAction SilentlyContinue) -or
            [bool]($packages | Where-Object Name -Match '^OpenAI\.Codex$') -or
            [bool]($installed | Where-Object DisplayName -Match '^(OpenAI )?Codex$')
        pwsh = [bool](Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue) -or
            [bool]($installed | Where-Object DisplayName -Match '^PowerShell 7\b')
        windowsTerminal = @($packages | Where-Object Name -Match '^Microsoft\.WindowsTerminal(Preview|Canary)?$' |
            Select-Object -ExpandProperty PackageFamilyName)
        unpackagedTerminal = [bool](Get-Command WindowsTerminal.exe -CommandType Application -ErrorAction SilentlyContinue)
        git = [bool](Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue) -or
            [bool]($installed | Where-Object DisplayName -Match '^Git(?: version\b|$)')
        maven = [bool](Get-Command mvn -CommandType Application -ErrorAction SilentlyContinue) -or
            [bool](@($env:MAVEN_HOME, $env:M2_HOME) | Where-Object { $_ -and (Test-Path -LiteralPath (Join-Path $_ 'bin\mvn.cmd') -PathType Leaf) })
    }
}

function TestDBeaverInstalled($Installed, $Packages, $ProgramRoots, $Menus, $Desktops) {
    if ((Get-Command dbeaver.exe -CommandType Application -ErrorAction SilentlyContinue) -or
        ($Installed | Where-Object DisplayName -Match '^DBeaver\b') -or
        ($Packages | Where-Object Name -Match '^(?:[\w-]+\.)*DBeaver(?:$|[.-]|Community|CE$)')) {
        return $true
    }
    foreach ($root in $ProgramRoots) {
        foreach ($dir in Get-ChildItem -LiteralPath $root -Directory -Filter 'DBeaver*' -ErrorAction SilentlyContinue) {
            if (Test-Path -LiteralPath (Join-Path $dir.FullName 'dbeaver.exe') -PathType Leaf) { return $true }
        }
    }
    $shell = $null
    foreach ($root in (@($Menus) + @($Desktops)) | Where-Object { $_ } | Select-Object -Unique) {
        foreach ($link in Get-ChildItem -LiteralPath $root -Filter '*DBeaver*.lnk' -Recurse:($root -in $Menus) -File -ErrorAction SilentlyContinue) {
            try {
                if (-not $shell) { $shell = New-Object -ComObject WScript.Shell }
                $target = $shell.CreateShortcut($link.FullName).TargetPath
                if ($target -and [IO.Path]::GetFileName($target) -eq 'dbeaver.exe' -and
                    (Test-Path -LiteralPath $target -PathType Leaf)) { return $true }
            } catch { Write-Verbose "无法解析快捷方式：$($link.FullName)" }
        }
    }
    return $false
}

function MatchMigrationTarget($Record, $Apps) {
    $portable = ([string]$Record.portablePath).Replace('/','\')
    $reason = $null
    $manualImport = $false
    $missingSoftware = $false
    switch ($Record.module) {
        'idea' {
            $ideaPaths = @{settings='options';plugins='plugins';keymaps='keymaps';templates='templates';codeStyles='codestyles';inspections='inspection'}
            if ($portable -notmatch '^%APPDATA%\\JetBrains\\((?:IntelliJIdea|IdeaIC|IdeaIU)\d[\w.-]*)\\([^\\]+)$' -or
                $Matches[2] -ne $ideaPaths[$Record.item]) {
                $reason = '无法识别 IDEA 配置路径。'
            } else {
                $sourceVersion = $Matches[1]
                $relative = $Matches[2]
                if ($sourceVersion -notin $Apps.idea) {
                    if (-not $Apps.idea.Count) {
                        $reason = '未检测到 IntelliJ IDEA。'
                        $missingSoftware = $true
                    } elseif ($Apps.idea.Count -eq 1 -and $Record.item -eq 'settings') {
                        $manualImport = $true
                    } elseif ($Apps.idea.Count -eq 1 -and $Record.item -in 'keymaps','templates','codeStyles','inspections') {
                        $portable = "%APPDATA%\JetBrains\$($Apps.idea[0])\$relative"
                    } else {
                        $reason = '未找到匹配的 IDEA 版本，或已安装多个版本且无法唯一选择。跨版本仅恢复键位、模板、代码样式和检查配置。'
                    }
                }
            }
        }
        'dbeaver' {
            if (-not $Apps.dbeaver) { $reason = '未找到 DBeaver。'; $missingSoftware = $true }
            elseif ($env:DBEAVER_DATA -or $env:DBEAVER_WORKSPACE) { $reason = 'DBeaver 使用自定义工作区。' }
            elseif ($portable -match '^%APPDATA%\\DBeaverData\\(workspace[^\\]*)\\' -and $Matches[1] -ne 'workspace6' -and
                -not (Test-Path -LiteralPath (ResolveContainedPath $env:APPDATA "DBeaverData\$($Matches[1])") -PathType Container)) {
                $reason = '未找到对应的 DBeaver 工作区。'
            }
        }
        'powershell' {
            if ($portable.StartsWith('%MYDOCUMENTS%\PowerShell\',[StringComparison]::OrdinalIgnoreCase) -and -not $Apps.pwsh) {
                $reason = '未找到 PowerShell 7。'
                $missingSoftware = $true
            }
        }
        'windowsTerminal' {
            if ($portable -match '^%LOCALAPPDATA%\\Packages\\([^\\]+)\\LocalState\\') {
                if ($Matches[1] -notin $Apps.windowsTerminal) {
                    $reason = '未找到备份对应的 Windows Terminal 渠道。'
                    $missingSoftware = $Matches[1] -like 'Microsoft.WindowsTerminal_*' -and -not ($Apps.windowsTerminal -or $Apps.unpackagedTerminal)
                }
            } elseif (-not $Apps.unpackagedTerminal -or $portable -notmatch '^%LOCALAPPDATA%\\Microsoft\\Windows Terminal\\') {
                $reason = '未找到备份对应的 Windows Terminal 安装。'
            }
        }
        default {
            if (-not $Apps[$Record.module]) { $reason = "未检测到对应的软件：$($Record.module)。"; $missingSoftware = $true }
        }
    }
    return [pscustomobject]@{ portablePath = $portable; reason = $reason; manualImport = $manualImport; missingSoftware = $missingSoftware }
}

function NewIdeaImportArchive([string]$Payload) {
    $allowed = @('editor.xml','editor-font.xml','console-font.xml','terminal-font.xml',
        'filetypes.xml','diff.xml','find.xml','findUsages.xml','keymap.xml','ide.general.xml','windows/keymap.xml')
    $files = @(foreach ($file in GetBackupFiles $Payload) {
        $relative = $file.FullName.Substring($Payload.TrimEnd('\').Length + 1).Replace('\','/')
        $archivePath = $allowed | Where-Object { $_ -eq $relative }
        [pscustomobject]@{file=$relative;source=$file.FullName;archivePath=$archivePath}
    })
    $included = @($files | Where-Object archivePath)
    if (-not $included.Count) { throw '备份中没有可整理的基础设置。' }
    Add-Type -AssemblyName System.IO.Compression,System.IO.Compression.FileSystem
    $root = ResolveContainedPath $env:LOCALAPPDATA ('DeskPort\idea-import\' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    $zip = Join-Path $root 'idea-settings.zip'
    $temporary = $zip + '.tmp'
    try {
        $archive = [IO.Compression.ZipFile]::Open($temporary,[IO.Compression.ZipArchiveMode]::Create)
        try {
            # IntelliJ IDEA requires the root marker from its Export Settings action.
            [void]$archive.CreateEntry('IntelliJ IDEA Global Settings')
            foreach ($entry in $included) {
                $xml = New-Object Xml.XmlDocument
                $xml.XmlResolver = $null
                $xml.Load($entry.source)
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$entry.source,('options/' + $entry.archivePath))
            }
        } finally {
            $archive.Dispose()
        }
        $report = @($files | ForEach-Object { [pscustomobject]@{file=$_.file;included=[bool]$_.archivePath} })
        ConvertTo-Json -InputObject $report -Depth 5 | Set-Content -LiteralPath (Join-Path $root 'import-files.json') -Encoding UTF8
        [IO.File]::Move($temporary,$zip)
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    }
    return $zip
}
