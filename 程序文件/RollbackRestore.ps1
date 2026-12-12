#requires -Version 5.1
param([switch]$Gui)
$ErrorActionPreference = 'Stop'
$entries = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'rollback.json') -Raw -Encoding UTF8 | ConvertFrom-Json)
if (-not $entries) { Write-Host '本次恢复没有可撤销的文件。'; return }
$entries = @($entries)
Write-Host '回滚本次配置恢复；恢复后被修改的文件将跳过。新建的空目录保留。'
if ($Gui) {
    Add-Type -AssemblyName System.Windows.Forms
    if ([Windows.Forms.MessageBox]::Show('撤销本次恢复？恢复后被修改的文件将保留。请先关闭相关软件。','撤销恢复','YesNo','Question') -ne 'Yes') { return }
} elseif ((Read-Host '输入 ROLLBACK 继续') -cne 'ROLLBACK') { return }
$result = @()
[array]::Reverse($entries)
foreach ($entry in $entries) {
    try {
        if (-not (Test-Path -LiteralPath $entry.target -PathType Leaf)) { throw '目标文件不存在，跳过。' }
        if ((Get-FileHash -LiteralPath $entry.target -Algorithm SHA256).Hash -ne $entry.hash) { throw '文件与恢复内容不一致，跳过。' }
        if ($entry.existed) {
            if (-not (Test-Path -LiteralPath $entry.snapshot -PathType Leaf)) { throw '快照缺失。' }
            if ($entry.originalHash -and (Get-FileHash -LiteralPath $entry.snapshot -Algorithm SHA256).Hash -ne $entry.originalHash) {
                throw '快照内容已变化，跳过。'
            }
            Copy-Item -LiteralPath $entry.snapshot -Destination $entry.target -Force
        } else {
            Remove-Item -LiteralPath $entry.target -Force
        }
        $result += [pscustomobject]@{target=$entry.target;status='rolledBack'}
    } catch {
        $result += [pscustomobject]@{target=$entry.target;status='skippedOrFailed';error=$_.Exception.Message}
    }
}
$result | Format-Table -Wrap
ConvertTo-Json -InputObject $result -Depth 6 | Set-Content -LiteralPath (Join-Path $PSScriptRoot 'rollback-report.json') -Encoding UTF8
if ($Gui) {
    $done=@($result | Where-Object status -eq rolledBack).Count
    $other=@($result | Where-Object status -ne rolledBack).Count
    [void][Windows.Forms.MessageBox]::Show("已撤销 $done 个文件，跳过或失败 $other 个。详情见快照目录内 rollback-report.json。", '撤销结果')
} else { Read-Host '回滚结束，回车关闭' }
