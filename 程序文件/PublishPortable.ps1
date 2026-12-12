# Publish only a verified directory. The launcher ignores interrupted transfers.
function PublishDeskPort([string]$Destination,[string]$Runtime,[string]$Launcher,[string]$SetName) {
    if ($Destination -notmatch '^[A-Za-z]:\\' -or -not [IO.Directory]::Exists($Destination)) {
        throw '保存位置不可用，请检查设备连接后重试。'
    }
    $root = [IO.Path]::GetFullPath($Destination)
    $data = ResolveContainedPath $root 'DeskPortData'
    $entry = ResolveContainedPath $root '恢复工作环境.wsf'
    $launcherHash = (Get-FileHash -LiteralPath $Launcher).Hash
    $stamp = $SetName.Split('_',2)[1]
    $versionName = "DeskPortBackup_$stamp"
    if (Test-Path -LiteralPath $entry) {
        if (-not [IO.File]::Exists($entry)) { throw '恢复入口位置已被占用。' }
        $existingHash = (Get-FileHash -LiteralPath $entry).Hash
        # The first DeskPort launcher (LF or CRLF) only understands the legacy outer folder and bootstrap name.
        if ($existingHash -in '175CCFFE768A76AEF797866E00A2BAD3EE38E161B4FC6BD9E7D29FA100066F04',
                             '39F065239D3CEED4DF7A495DC0933CE8304D341D5AC03B0B6B67DDD983E57E46') {
            $launcherHash = $existingHash
            $versionName = "OfficeBackup_$stamp"
            Copy-Item -LiteralPath (Join-Path $Runtime 'StartDeskPortGui.ps1') -Destination (Join-Path $Runtime 'StartOfficeSetupGui.ps1')
        } elseif ($existingHash -ne $launcherHash) {
            throw '此位置已有不同的「恢复工作环境.wsf」，请更换保存位置。'
        }
    }
    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($root))
    $files = @(GetBackupFiles $Runtime -IncludeDirectories)
    $size = ($files | Where-Object { -not $_.PSIsContainer } | Measure-Object Length -Sum).Sum
    if ($drive.AvailableFreeSpace -lt $size + (Get-Item -LiteralPath $Launcher).Length) {
        throw '剩余空间不足，请选择其他位置。'
    }
    [void][IO.Directory]::CreateDirectory($data)
    $latest = Get-ChildItem -LiteralPath $data -Directory -Force |
        Where-Object { $_.Name -match '^(DeskPortBackup|OfficeBackup)_\d{8}_\d{6}_\d{3}$' -and [IO.File]::Exists((Join-Path $_.FullName 'ready')) } |
        Sort-Object { $_.Name.Split('_',2)[1] } -Descending | Select-Object -First 1
    if ($latest -and $latest.Name.Split('_',2)[1] -ge $stamp) {
        throw '此位置已有相同或更新的备份，请检查系统时间或更换保存位置。'
    }
    $pending = ResolveContainedPath $data $versionName
    Write-Progress -Activity '迁移工作环境' -Status '正在复制配置和恢复工具'
    # Never clear an existing backup, even if the device is disconnected mid-copy.
    New-Item -ItemType Directory -Path $pending -ErrorAction Stop | Out-Null
    foreach ($file in $files) {
        $target = Join-Path $pending $file.FullName.Substring($Runtime.Length + 1)
        if ($file.PSIsContainer) { [void][IO.Directory]::CreateDirectory($target) }
        else { [IO.File]::Copy($file.FullName,$target) }
    }
    Write-Progress -Activity '迁移工作环境' -Status '正在检查文件是否完整'
    foreach ($file in $files) {
        if ($file.PSIsContainer) { continue }
        $target = Join-Path $pending $file.FullName.Substring($Runtime.Length + 1)
        if ((Get-FileHash -LiteralPath $file.FullName).Hash -ne (Get-FileHash -LiteralPath $target).Hash) {
            throw "写入校验失败：$($file.Name)。请检查设备后重试。"
        }
    }
    TestBackupSet (Join-Path $pending "transfer\$SetName") | Out-Null
    if (-not [IO.File]::Exists($entry)) {
        $tempEntry = Join-Path $pending 'launcher.tmp'
        [IO.File]::Copy($Launcher,$tempEntry)
        if ((Get-FileHash -LiteralPath $tempEntry).Hash -ne $launcherHash) { throw '恢复入口校验失败。' }
        [IO.File]::Move($tempEntry,$entry)
    }
    if ((Get-FileHash -LiteralPath $entry).Hash -ne $launcherHash) { throw '恢复入口已变化，请重新检查设备。' }
    # Publish with a single create, without renaming a tree that may still have open handles.
    [IO.File]::Open((Join-Path $pending 'ready'),[IO.FileMode]::CreateNew).Dispose()
    return $entry
}
