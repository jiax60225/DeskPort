$nppFiles = @('config.xml','shortcuts.xml','stylers.xml','langs.xml','contextMenu.xml','nativeLang.xml','userDefineLang.xml','toolbarButtonsConf.xml','tabContextMenu.xml')
$nppDirs = @('themes','userDefineLangs','functionList','autoCompletion')

function GetNppInstall {
    $keys = @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
    $paths = @(
        foreach ($app in Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object DisplayName -Like 'Notepad++*') {
            if ($app.DisplayIcon -match '^\s*"?([^"]*?notepad\+\+\.exe)"?(?:,-?\d+)?$') { $Matches[1] }
            if ($app.InstallLocation) { Join-Path $app.InstallLocation 'notepad++.exe' }
        }
        (Get-Command 'notepad++.exe' -CommandType Application -ErrorAction SilentlyContinue).Source
        foreach ($baseDir in @($env:ProgramFiles,[Environment]::GetEnvironmentVariable('ProgramFiles(x86)'),(Join-Path $env:LOCALAPPDATA 'Programs'))) {
            if ($baseDir) { Join-Path $baseDir 'Notepad++\notepad++.exe' }
        }
    )
    $exe = $paths | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -First 1
    if (-not $exe) { return }
    $root = Split-Path $exe -Parent
    $settings = Join-Path $env:APPDATA 'Notepad++'
    if (Test-Path -LiteralPath (Join-Path $root 'doLocalConf.xml')) { $settings = $root }
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($exe))
    try {
        $reader.BaseStream.Position = 60
        $reader.BaseStream.Position = $reader.ReadInt32()
        if ($reader.ReadUInt32() -ne 0x4550) { throw "无法识别 Notepad++ 程序架构。" }
        $machine = $reader.ReadUInt16()
    } finally { $reader.Dispose() }
    return [pscustomobject]@{root=$root;settings=$settings;machine=$machine}
}

function AddNppSpecs($list,$install) {
    if (-not $install) { return }
    foreach ($name in $nppFiles) {
        AddSpec $list notepadpp settings (Join-Path $install.settings $name) File None $true "settings/$name"
    }
    foreach ($name in $nppDirs) {
        AddSpec $list notepadpp settings (Join-Path $install.settings $name) Directory None $true "settings/$name"
    }
    AddSpec $list notepadpp pluginSettings (Join-Path $install.settings 'plugins\Config') Directory None $true 'pluginSettings'
    foreach ($dir in Get-ChildItem -LiteralPath (Join-Path $install.root 'plugins') -Directory -ErrorAction SilentlyContinue) {
        if ($dir.Name -notin 'Config','disabled' -and (Get-ChildItem -LiteralPath $dir.FullName -File -Filter '*.dll' | Select-Object -First 1)) {
            AddSpec $list notepadpp plugins $dir.FullName Directory None $true "plugins/$($install.machine)/$($dir.Name)"
        }
    }
}

function GetNppRestorePath($record,$install) {
    if (-not $install) { return }
    $parts = $record.portablePath.Split('/')
    if ($record.item -eq 'settings' -and $parts.Count -eq 2 -and $parts[0] -eq 'settings') {
        if (($record.kind -eq 'File' -and $parts[1] -in $nppFiles) -or ($record.kind -eq 'Directory' -and $parts[1] -in $nppDirs)) {
            return ResolveContainedPath $install.settings $parts[1]
        }
    }
    if ($record.kind -eq 'Directory' -and $record.item -eq 'pluginSettings' -and $record.portablePath -eq 'pluginSettings') {
        return ResolveContainedPath $install.settings 'plugins\Config'
    }
    if ($record.kind -eq 'Directory' -and $record.item -eq 'plugins' -and $parts.Count -eq 3 -and $parts[0] -eq 'plugins' -and
        $parts[1] -match '^\d+$' -and $parts[2] -notmatch '[\\/]' -and $parts[2] -notin 'Config','disabled') {
        if ($parts[1] -ne [string]$install.machine) { return }
        return ResolveContainedPath $install.root "plugins\$($parts[2])"
    }
    throw "无效的 Notepad++ 配置项目：$($record.portablePath)"
}
