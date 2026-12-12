function InitializeMigrationUI {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
}
function GetMigrationModuleLabel([string]$Module,$Config=$script:Cfg) {
    if ($Module -like 'custom_*') {
        $display = $Config.modules.$Module.label
        if ($display) { return $display }
        return '自定义软件'
    }
    $labels = @{
        notepadpp='Notepad++'; dbeaver='DBeaver'; idea='IntelliJ IDEA'; codex='Codex'
        powershell='PowerShell'; windowsTerminal='Windows Terminal'; git='Git'; maven='Maven'; jdk='JDK'
    }
    if ($labels[$Module]) { return $labels[$Module] }
    return $Module
}
function GetMigrationItemLabel([string]$Item) {
    $labels = @{
        pluginSettings='插件配置'; connections='数据库连接'; drivers='数据库驱动'; sqlScripts='SQL 脚本'; uiSettings='界面设置'
        settings='设置'; plugins='插件'; keymaps='键位'; templates='模板'; codeStyles='代码样式'; inspections='检查配置'
        config='配置文件'; agents='AGENTS.md'; rules='规则'; skills='技能'; profile='启动配置'; scripts='脚本'
        modules='模块'; inventory='环境清单'; environment='环境变量'; fragments='配置片段'; ignore='全局忽略规则'; toolchains='工具链'
    }
    if ($labels[$Item]) { return $labels[$Item] }
    return $Item
}
function FormatMigrationModules($Rows,$Config=$script:Cfg) {
    $labels = $Rows | Select-Object -ExpandProperty module -Unique | ForEach-Object { GetMigrationModuleLabel $_ $Config }
    return ($labels -join '、')
}
function NewDeskPortWindow {
    Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
    $window = [Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'DeskPort.xaml')))
    $view = @{Window=$window}
    foreach ($name in 'Heading','Subtitle','Scope','Label','Summary','DestinationCard','Destination','Hint','DetailCard','More','Details','Busy','Notice','Actions','Primary') {
        $view[$name] = $window.FindName($name)
    }
    return $view
}

function AddDeskAction($View,[string]$Caption,[scriptblock]$Click) {
    $button = [Windows.Controls.Button]::new()
    $button.Content = $Caption
    $button.Add_Click($Click)
    [void]$View.Actions.Children.Add($button)
}

function AddIdeaImportButton($View,$Rows) {
    $imports = @($Rows | Where-Object status -eq 'manualImport')
    if (-not $imports.Count) { return }
    $makeArchive = ${function:NewIdeaImportArchive}
    AddDeskAction $View '导入 IDEA 主设置' ({
        try {
            foreach ($row in $imports) {
                $archive = & $makeArchive $row.importPayload
                Start-Process explorer.exe -ArgumentList ('/select,"{0}"' -f $archive)
            }
            [void][Windows.MessageBox]::Show('请先在 IDEA 中导出当前设置作为备份，再选择 File > Manage IDE Settings > Import Settings，选择已定位的 idea-settings.zip。IDEA 原生导入不属于本工具的撤销范围。','IDEA 跨版本导入')
        } catch { [void][Windows.MessageBox]::Show($_.Exception.Message,'整理导入设置失败') }
    }.GetNewClosure())
}
function ConfirmMigrationRestore($Plan,$Skipped,[string]$BackupLabel,[string]$JdkDetails,[string]$PowerShellDetails,$InstallResults,[string]$SourceComputer,$Owner) {
    $count=@($Plan).Count
    $missing = @($Skipped | Where-Object missingSoftware)
    $otherSkipped = @($Skipped | Where-Object { $_.status -eq 'skipped' -and -not $_.missingSoftware })
    $details=($Plan | Format-Table module,item,kind,target -AutoSize -Wrap | Out-String -Width 200)
    $details += ($Skipped | Format-Table module,item,reason -AutoSize -Wrap | Out-String -Width 200)
    $inventories = @($JdkDetails,$PowerShellDetails | Where-Object { $_ })
    $inventoryOnly = $inventories.Count -gt 0 -and -not $count -and -not $Skipped -and -not $InstallResults
    $summary = "备份：$BackupLabel"
    if ($SourceComputer) { $summary += "`r`n来源电脑：$SourceComputer　当前电脑：$env:COMPUTERNAME" }
    foreach ($custom in $Plan | Where-Object module -like 'custom_*') {
        $summary += "`r`n$(GetMigrationModuleLabel $custom.module) 将写入 $($custom.target)"
    }
    $detailsLabel = '查看详情'
    if ($inventoryOnly) {
        $inventoryLabel = if ($inventories.Count -gt 1) { '迁移清单' } elseif ($JdkDetails) { 'JDK 清单' } else { 'PowerShell 清单' }
        $detailsLabel = "查看 $inventoryLabel"
    } else {
        if ($count) { $summary += "`r`n可恢复：$(FormatMigrationModules $Plan)" }
        if ($missing.Count) {
            $names = $missing | Select-Object -ExpandProperty module -Unique | ForEach-Object {
                if ($_ -eq 'powershell') { 'PowerShell 7' } else { GetMigrationModuleLabel $_ }
            }
            $summary += "`r`n未检测到：$($names -join '、')"
        }
        if ($otherSkipped.Count) { $summary += "`r`n部分配置将跳过：$(FormatMigrationModules $otherSkipped)" }
        if ($Skipped | Where-Object status -eq 'manualImport') { $summary += "`r`nIDEA 主设置需手动导入。" }
    }
    if ($count) { $summary += "`r`n请先关闭相关软件。覆盖前自动保存快照。" }
    if ($inventories.Count) {
        $details = ($details.TrimEnd() + "`r`n`r`n" + ($inventories -join "`r`n`r`n")).TrimStart()
        $summary += "`r`n点击「$detailsLabel」查看旧电脑的清单。"
    }
    if ($InstallResults) {
        $lines = foreach ($result in $InstallResults) {
            if ($result.error) { "$($result.name)：安装失败。$($result.error)" }
            else { "$($result.name)：安装命令已完成。" }
        }
        $details += "`r`n`r`n本次软件安装结果：`r`n" + ($lines -join "`r`n")
        if ($InstallResults | Where-Object error) { $summary += "`r`n部分软件安装未完成，查看详情了解原因。" }
    }
    try { $installPackages = @(GetMissingSoftwarePackages $missing) }
    catch { $details += "`r`n无法读取可选安装清单：$($_.Exception.Message)" }
    $view = NewDeskPortWindow
    $view.Heading.Text = if ($count) { '恢复你的工作环境' } else { '查看迁移内容' }
    $view.Subtitle.Text = if ($count) { '确认后才会写入配置，原有文件会先备份。' } else { '本次没有可直接写入的配置。' }
    $view.Label.Text = if ($count) { "可恢复 $count 项配置" } else { '迁移清单' }
    $view.Summary.Text = $summary
    $view.DetailCard.Visibility = 'Visible'
    $view.More.Header = $detailsLabel
    $view.More.IsExpanded = $inventoryOnly -or -not $count
    $view.Details.Text = $details.Trim()
    $state = @{decision='Cancel';installResults=@()}
    if ($count) {
        $view.Primary.Content = '一键恢复'
        $view.Primary.Add_Click({ $state.decision='OK'; $view.Window.Close() })
        AddDeskAction $view '取消' { $view.Window.Close() }
    } else {
        AddIdeaImportButton $view $Skipped
        $view.Primary.Content = '关闭'
        $view.Primary.Add_Click({ $view.Window.Close() })
    }
    if ($installPackages.Count) {
        AddDeskAction $view '安装缺少的软件' {
            $names = $installPackages.name -join '、'
            if ([Windows.MessageBox]::Show($view.Window,"将安装 $names。可能需要管理员权限，是否继续？",'软件安装','YesNo','Question') -ne 'Yes') { return }
            try { $state.installResults = @(InstallSelected -OneClick -Packages $installPackages) }
            catch { $state.installResults = @([pscustomobject]@{name='WinGet';error=$_.Exception.Message}) }
            $state.decision='Retry'
            $view.Window.Close()
        }
    }
    [void]$view.Window.ShowDialog()
    return [pscustomobject]$state
}
function ShowMigrationResult($Report,[string]$ReportDir,[string]$Snapshot,[string]$ReportError,$Owner) {
    $ok = @($Report | Where-Object status -eq 'restored').Count
    $followUp = @(foreach ($row in $Report | Where-Object status -ne 'restored') {
        $module = GetMigrationModuleLabel $row.module
        $item = GetMigrationItemLabel $row.item
        $message = switch ($row.status) {
            'failed' { "恢复失败。$($row.error)" }
            'skipped' { "已跳过。$($row.reason)" }
            'manualImport' { $row.reason }
        }
        "$module · $item`r`n$message"
    })
    $summary = if ($followUp.Count) { "已恢复 $ok 项配置，下方列出了需要查看的项目。" } else { "已恢复 $ok 项配置。" }
    $details = if ($followUp.Count) { $followUp -join "`r`n`r`n" } else { $Report | Format-List * | Out-String -Width 200 }
    $fileRows = @($Report | Where-Object { $_.PSObject.Properties['filesRestored'] })
    if ($fileRows.Count) {
        $restoredFiles = ($fileRows | Measure-Object -Property filesRestored -Sum).Sum
        $failedFiles = ($fileRows | Measure-Object -Property filesFailed -Sum).Sum
        $unchangedFiles = ($fileRows | Measure-Object -Property filesUnchanged -Sum).Sum
        $summary += "`r`n文件：已写入 $restoredFiles 个，失败 $failedFiles 个，无需更改 $unchangedFiles 个。"
    }
    if ($ReportError) {
        $summary += "`r`n恢复报告保存失败，原因见详情。"
        $details = "$ReportError`r`n`r`n$details"
    }
    $view = NewDeskPortWindow
    $view.Heading.Text = if ($Report | Where-Object status -eq 'failed') { '部分配置未能恢复' }
        elseif ($followUp.Count -or $ReportError) { '还有项目需要处理' } else { '工作环境已恢复' }
    $view.Subtitle.Text = '重新打开相关软件，查看恢复后的设置。'
    $view.Label.Text = '恢复结果'
    $view.Summary.Text = $summary
    $view.DetailCard.Visibility = 'Visible'
    $view.More.IsExpanded = $followUp.Count -gt 0 -or [bool]$ReportError
    $view.Details.Text = $details.Trim()
    $view.Primary.Content = '完成'
    $view.Primary.Add_Click({ $view.Window.Close() })
    AddIdeaImportButton $view $Report
    if ($ReportDir) {
        AddDeskAction $view '打开报告' { Start-Process explorer.exe -ArgumentList ('"{0}"' -f $ReportDir) }
    }
    if ($Snapshot -and (Test-Path -LiteralPath (Join-Path $Snapshot 'rollback.json'))) {
        AddDeskAction $view '撤销本次恢复' {
            Start-Process powershell.exe -ArgumentList ('-NoProfile -STA -ExecutionPolicy RemoteSigned -File "{0}" -Gui' -f (Join-Path $Snapshot 'RollbackRestore.ps1'))
        }
    }
    [void]$view.Window.ShowDialog()
}
