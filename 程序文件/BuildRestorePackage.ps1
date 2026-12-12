param(
    [Parameter(Mandatory=$true)][string]$SetPath,
    [Parameter(Mandatory=$true)][string]$ConfigJson,
    [ValidateNotNullOrEmpty()][string]$PortableRoot,
    [ValidateNotNullOrEmpty()][string]$SingleFileRoot,
    [switch]$IsoImage
)
$ErrorActionPreference = 'Stop'
$baseDir = $PSScriptRoot
$projectRoot = Split-Path -Parent $baseDir
$setName = (Get-Item -LiteralPath $SetPath).Name
if ($setName -notmatch '^(DeskPortBackup|OfficeBackup)_\d{8}_\d{6}_\d{3}$') { throw "备份目录名称无效：$setName" }
TestBackupSet $SetPath | Out-Null
$buildRoot = ResolveContainedPath $projectRoot ('.tmp\p-' + [Guid]::NewGuid().ToString('N').Substring(16))
$stage = Join-Path $buildRoot 'content'
$runtime = Join-Path $stage 'DeskPort'
$outputDir = ResolveContainedPath $projectRoot '恢复包'
$outputFile = Join-Path $outputDir '复制到新电脑.zip'
New-Item -ItemType Directory -Path $buildRoot | Out-Null
try {
    $transferDir = Join-Path $runtime 'transfer'
    $configDir = Join-Path $runtime 'config'
    New-Item -ItemType Directory -Path $transferDir,$configDir -Force | Out-Null
    foreach ($file in 'DeskPort.ps1','StartDeskPortGui.ps1','MigrationTargets.ps1','NotepadPlusPlus.ps1','RollbackRestore.ps1','MigrationUI.ps1','DeskPort.xaml') {
        Copy-Item -LiteralPath (Join-Path $baseDir $file) -Destination $runtime
    }
    Set-Content -LiteralPath (Join-Path $configDir 'migration.json') -Value $ConfigJson -Encoding UTF8
    Copy-Item -LiteralPath (Join-Path $baseDir 'config\software.json') -Destination $configDir
    Copy-Item -LiteralPath $SetPath -Destination $transferDir -Recurse -Force
    $launcher = Join-Path $projectRoot 'DeskPort.wsf'
    if ($PSBoundParameters.ContainsKey('PortableRoot')) {
        . (Join-Path $baseDir 'PublishPortable.ps1')
        PublishDeskPort $PortableRoot $runtime $launcher $setName
        return
    }
    Write-Progress -Activity '生成迁移包' -Status '正在打包并校验 ZIP'
    Copy-Item -LiteralPath $launcher -Destination (Join-Path $stage '开始恢复.wsf')

    Add-Type -AssemblyName System.IO.Compression,System.IO.Compression.FileSystem
    $zip = Join-Path $buildRoot 'backup.zip'
    $archive = [IO.Compression.ZipFile]::Open($zip,[IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($entry in GetBackupFiles $stage -IncludeDirectories) {
            $relative = $entry.FullName.Substring($stage.Length + 1).Replace('\','/')
            if ($entry.PSIsContainer) { [void]$archive.CreateEntry("$relative/") }
            else { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$entry.FullName,$relative) }
        }
    } finally { $archive.Dispose() }

    $verified = Join-Path $buildRoot 'verified'
    [IO.Compression.ZipFile]::ExtractToDirectory($zip,$verified)
    $checked = TestBackupSet (Join-Path $verified "DeskPort\transfer\$setName")
    foreach ($file in GetBackupFiles $stage) {
        $relative = $file.FullName.Substring($stage.Length + 1)
        if ($relative -like 'DeskPort\transfer\*') { continue }
        $unpacked = Join-Path $verified $relative
        if ((Get-FileHash -LiteralPath $unpacked).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) {
            throw "恢复包校验失败：$relative"
        }
    }
    Write-Host "ZIP 解压及 SHA-256 校验通过：$checked 个备份文件。" -ForegroundColor Green

    if ($PSBoundParameters.ContainsKey('SingleFileRoot')) {
        Write-Progress -Activity '生成迁移包' -Status '正在生成独立恢复文件'
        . (Join-Path $baseDir 'SingleFile.ps1')
        PublishDeskPortFile $SingleFileRoot $zip $setName $stage -IsoImage:$IsoImage
        return
    }
    New-Item -ItemType Directory -Force -Path $outputDir | Out-Null
    if (Test-Path -LiteralPath $outputFile) {
        $history = ResolveContainedPath $outputDir '历史版本'
        New-Item -ItemType Directory -Path $history -Force | Out-Null
        $archived = Join-Path $history ('恢复包_' + (Get-Date -Format 'yyyyMMdd_HHmmss_fff') + '_' + [Guid]::NewGuid().ToString('N').Substring(0,8) + '.zip')
        [IO.File]::Replace($zip,$outputFile,$archived)
    } else {
        [IO.File]::Move($zip,$outputFile)
    }
    Write-Host "全部解压 ZIP 后，双击「开始恢复.wsf」：$outputFile" -ForegroundColor Green
    Write-Output $outputFile
} finally {
    if ((Resolve-Path -LiteralPath $buildRoot).Path -eq $buildRoot -and (Split-Path $buildRoot -Parent) -eq (Join-Path $projectRoot '.tmp')) {
        Remove-Item -LiteralPath $buildRoot -Recurse -Force
    }
}
