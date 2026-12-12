param(
    [Parameter(Mandatory=$true)]
    [string]$ScriptPath
)

$ErrorActionPreference = "Stop"
Write-Host "实际脚本：$ScriptPath" -ForegroundColor Cyan

if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
    Write-Host "未找到 DeskPort.ps1，请确认解压目录。" -ForegroundColor Red
    exit 2
}

$content = Get-Content -LiteralPath $ScriptPath -Raw
if ($content -match '(?im)\$home\s*=') {
    Write-Host "检查失败：这是旧版脚本，存在 `$home` 与 `$HOME` 冲突。" -ForegroundColor Red
    exit 1
}
if ($content -notmatch '(?im)\$userProfile\s*=') {
    Write-Host "检查失败：没有找到修复版标记，请重新解压完整 ZIP。" -ForegroundColor Red
    exit 1
}
if ($content -match '(?im)\$script:DeskPortVersion\s*=\s*"([^"]+)"') {
    Write-Host ("版本：{0}" -f $Matches[1]) -ForegroundColor Green
}
Write-Host "检查通过：没有发现 `$home` 赋值冲突。" -ForegroundColor Green
