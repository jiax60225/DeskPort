function NewDeskCheck($Target,[string]$Property,[string]$Caption) {
    $box = [Windows.Controls.CheckBox]::new()
    $box.Content = $Caption
    $box.VerticalContentAlignment = 'Center'
    $box.Margin = '10,6,12,6'
    $box.IsChecked = [bool]$Target.$Property
    $box.Tag = @{Target=$Target;Property=$Property}
    $box.Add_Click({
        param($sender,$e)
        $sender.Tag.Target | Add-Member -NotePropertyName $sender.Tag.Property -NotePropertyValue ([bool]$sender.IsChecked) -Force
        $e.Handled = $true
    })
    return $box
}

function AddCustomSetting($Config,[string]$Path) {
    $source = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $kind = if ($source.PSIsContainer) { 'Directory' } else { 'File' }
    $relative = Portable $source.FullName
    [void](ResolveCustomSetting $relative $kind)
    foreach ($existing in $Config.modules.PSObject.Properties | Where-Object Name -Like 'custom_*') {
        $other = [string]$existing.Value.items.settings.path
        if ($relative -eq $other -or $relative.StartsWith($other + '\',[StringComparison]::OrdinalIgnoreCase) -or
            $other.StartsWith($relative + '\',[StringComparison]::OrdinalIgnoreCase)) {
            throw '这个位置已经添加，或与已选的自定义目录重叠。'
        }
    }
    $name = 'custom_' + [guid]::NewGuid().ToString('N')
    $module = [pscustomobject]@{
        enabled=$true
        label=$source.Name
        items=[pscustomobject]@{settings=[pscustomobject]@{path=$relative;kind=$kind;backup=$true;restore=$true}}
    }
    $Config.modules | Add-Member -NotePropertyName $name -NotePropertyValue $module
    return $Config.modules.PSObject.Properties[$name]
}

function AddCustomCard($View,$List,$Config,$Entry) {
    $module = $Entry.Value
    $item = $module.items.settings
    $card = [Windows.Controls.Border]::new()
    $card.Style = $View.Window.FindResource('Card')
    $card.Padding = '16,10'
    $card.Margin = '0,0,6,8'
    $panel = [Windows.Controls.StackPanel]::new()
    $row = [Windows.Controls.DockPanel]::new()
    $remove = [Windows.Controls.Button]::new()
    $remove.Content = '移出范围'
    $remove.ToolTip = '只移除迁移规则，不删除文件'
    $remove.Tag = @{key=$Entry.Name;parent=$List;card=$card;modules=$Config.modules}
    $remove.Add_Click({
        param($sender,$eventArgs)
        $info = $sender.Tag
        $info.modules.PSObject.Properties.Remove($info.key)
        $info.parent.Children.Remove($info.card)
    })
    [Windows.Controls.DockPanel]::SetDock($remove,'Right')
    [void]$row.Children.Add($remove)
    $enabled = NewDeskCheck $module 'enabled' '自定义'
    [void]$row.Children.Add($enabled)
    $label = [Windows.Controls.TextBox]::new()
    $label.Text = $module.label
    $label.MaxLength = 64
    $label.Tag = $module
    $label.Padding = '6,3'
    $label.VerticalAlignment = 'Center'
    $label.Margin = '0,0,15,0'
    $label.ToolTip = '可修改显示名称'
    $label.Add_TextChanged({ param($sender,$e) $sender.Tag.label = $sender.Text.Trim() })
    [void]$row.Children.Add($label)
    [void]$panel.Children.Add($row)
    $details = [Windows.Controls.DockPanel]::new()
    foreach ($flag in 'restore','backup') {
        $caption = if ($flag -eq 'backup') { '备份' } else { '恢复' }
        $check = NewDeskCheck $item $flag $caption
        [Windows.Controls.DockPanel]::SetDock($check,'Right')
        [void]$details.Children.Add($check)
    }
    $path = [Windows.Controls.TextBlock]::new()
    $path.Text = $item.path
    $path.TextWrapping = 'Wrap'
    $path.Margin = '10,4,8,4'
    $path.Foreground = '#475F7E'
    [void]$details.Children.Add($path)
    [void]$panel.Children.Add($details)
    $card.Child = $panel
    $List.Children.Insert(0,$card)
    $card.BringIntoView()
}

function SelectCustomSetting([string]$Kind) {
    if ($Kind -eq 'File') {
        $picker = [Microsoft.Win32.OpenFileDialog]::new()
        $picker.Title = '选择软件配置文件'
        $picker.InitialDirectory = $env:APPDATA
        if ($picker.ShowDialog()) { return $picker.FileName }
    } else {
        Add-Type -AssemblyName System.Windows.Forms
        $picker = [Windows.Forms.FolderBrowserDialog]::new()
        try {
            $picker.Description = '选择单个软件的配置子目录，请勿选择安装目录或包含密码的目录。'
            $picker.SelectedPath = $env:APPDATA
            if ($picker.ShowDialog() -eq 'OK') { return $picker.SelectedPath }
        } finally { $picker.Dispose() }
    }
}

function ShowDeskPortScope($Config,$Owner) {
    $view = NewDeskPortWindow
    if ($Owner) { $view.Window.Owner = $Owner; $view.Window.WindowStartupLocation = 'CenterOwner' }
    $view.Heading.Text = '选择迁移内容'
    $view.Subtitle.Text = '列表里没有？在下方添加配置文件或文件夹。请避开密码和令牌。'
    $view.Window.FindName('SummaryCard').Visibility = 'Collapsed'
    $list = $view.Window.FindName('ScopeList')
    foreach ($module in $Config.modules.PSObject.Properties) {
        if ($module.Name -like 'custom_*') {
            AddCustomCard $view $list $Config $module
            continue
        }
        $card = [Windows.Controls.Border]::new()
        $card.Style = $view.Window.FindResource('Card')
        $card.Padding = '14,6'
        $card.Margin = '0,0,6,7'
        $expander = [Windows.Controls.Expander]::new()
        $expander.VerticalContentAlignment = 'Center'
        $box = NewDeskCheck $module.Value 'enabled' (GetMigrationModuleLabel $module.Name)
        $box.FontWeight = 'SemiBold'
        $box.FontSize = 15
        $expander.Header = $box
        $items = [Windows.Controls.StackPanel]::new()
        $items.Margin = '34,4,0,4'
        $expander.Content = $items
        foreach ($item in $module.Value.items.PSObject.Properties) {
            $row = [Windows.Controls.DockPanel]::new()
            foreach ($key in 'restore','backup') {
                $caption = if ($key -eq 'backup') { '备份' } else { '恢复' }
                $flag = NewDeskCheck $item.Value $key $caption
                [Windows.Controls.DockPanel]::SetDock($flag,'Right')
                [void]$row.Children.Add($flag)
            }
            $label = [Windows.Controls.TextBlock]::new()
            $label.VerticalAlignment = 'Center'
            $label.Text = GetMigrationItemLabel $item.Name
            [void]$row.Children.Add($label)
            [void]$items.Children.Add($row)
        }
        $card.Child = $expander
        [void]$list.Children.Add($card)
    }
    $add = {
        param($sender,$e)
        try {
            $selected = SelectCustomSetting $sender.Tag
            if (-not $selected) { return }
            $entry = AddCustomSetting $Config $selected
            AddCustomCard $view $list $Config $entry
        } catch { [void][Windows.MessageBox]::Show($view.Window,$_.Exception.Message,'无法添加配置') }
    }
    AddDeskAction $view '添加配置文件' $add
    $view.Actions.Children[0].Tag = 'File'
    AddDeskAction $view '添加配置文件夹' $add
    $view.Actions.Children[1].Tag = 'Directory'
    AddDeskAction $view '取消' { $view.Window.Close() }
    $view.Primary.Content = '保存范围'
    $view.Primary.Add_Click({
        foreach ($entry in $Config.modules.PSObject.Properties | Where-Object Name -Like 'custom_*') {
            if (-not $entry.Value.label) { $entry.Value.label = Split-Path -Leaf $entry.Value.items.settings.path }
        }
        $view.Window.DialogResult = $true
    })
    return $view.Window.ShowDialog()
}

function SaveMigrationSettings($Config,[string]$Path,[string]$OriginalHash) {
    $temporary = Join-Path (Split-Path $Path -Parent) ('.migration-{0}.tmp' -f [Guid]::NewGuid().ToString('N'))
    try {
        ConvertTo-Json -InputObject $Config -Depth 100 | Set-Content -LiteralPath $temporary -Encoding UTF8
        if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ne $OriginalHash) {
            throw "迁移配置已在其他窗口修改。请重新打开设置后再保存。"
        }
        $savedHash = (Get-FileHash -LiteralPath $temporary -Algorithm SHA256).Hash
        [IO.File]::Replace($temporary, $Path, [NullString]::Value)
        return $savedHash
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary }
    }
}

function GetDeskPortDrives {
    foreach ($drive in [IO.DriveInfo]::GetDrives()) {
        try {
            if ($drive.DriveType -ne 'Removable' -or -not $drive.IsReady) { continue }
            $name = if ($drive.VolumeLabel) { $drive.VolumeLabel } else { '可移动磁盘' }
            [pscustomobject]@{
                Kind='USB'; Path=$drive.Name; Volume=$drive.VolumeLabel
                Label=('{0} ({1})    ·    可用 {2:N1} GB' -f $name,$drive.Name.TrimEnd('\'),($drive.AvailableFreeSpace / 1GB))
            }
        } catch [IO.IOException] { continue }
    }
}

function UpdateDeskPortDestinations($View,$State,[array]$Drives) {
    $key = ($Drives | ForEach-Object { $_.Path + $_.Volume }) -join '|'
    if ($State.Drives -eq $key) { return }
    $previous = $View.Destination.SelectedItem
    $State.Drives = $key
    $options = @($Drives) + @(
        [pscustomobject]@{Kind='Local'; Label='这台电脑    ·    单文件备份'; Path=$State.Local}
        if ($State.CanSend) {
            [pscustomobject]@{Kind='Folder'; Label='选择移动硬盘或其他文件夹…'; Path=''}
        } else {
            [pscustomobject]@{Kind='Folder'; Label='移动硬盘或其他文件夹    ·    便携版'; Path=''}
            [pscustomobject]@{Kind='Iso'; Label='高级选项    ·    导出 ISO 镜像'; Path=$State.Local}
            [pscustomobject]@{Kind='Zip'; Label='高级选项    ·    导出 ZIP 文件'; Path=''}
        }
    )
    $View.Destination.ItemsSource = $options
    if ($previous) {
        $View.Destination.SelectedItem = $options | Where-Object { $_.Kind -eq $previous.Kind -and $_.Path -eq $previous.Path -and $_.Volume -eq $previous.Volume } | Select-Object -First 1
    } elseif ($Drives.Count -le 1) { $View.Destination.SelectedIndex = 0 }
    if (-not $View.Destination.SelectedItem) {
        $View.Hint.Text = '请选择要使用的设备，或选择本地备份。'
        $View.Primary.IsEnabled = $false
    }
}

function UpdateDeskPortScope($View,$State) {
    $rows = @(GetSpecs $State.Config | Where-Object { Enabled $_.Module $_.Item 'backup' $State.Config })
    $State.HasItems = $rows.Count -gt 0
    $View.Primary.IsEnabled = $State.HasItems -and $null -ne $View.Destination.SelectedItem
    $missing = @($State.Config.modules.PSObject.Properties | Where-Object {
        $_.Name -like 'custom_*' -and (Enabled $_.Name 'settings' 'backup' $State.Config) -and $_.Name -notin $rows.Module
    } | ForEach-Object { $_.Value.label })
    $View.Notice.Text = if ($missing.Count) { "找不到 $($missing -join '、') 的配置，请在「调整范围」中重新添加或取消勾选。" } else { '' }
    if ($missing.Count) { $State.HasItems = $false; $View.Primary.IsEnabled = $false }
    if ($rows.Count) {
        $count = @($rows.Module | Sort-Object -Unique).Count
        $View.Label.Text = "已选 $count 项"
        $View.Summary.Text = FormatMigrationModules $rows $State.Config
    } else {
        $View.Label.Text = '还没有可备份的配置'
        $View.Summary.Text = '请点「调整范围」，选择这台电脑上的软件。'
    }
}

function OpenDeskPortBackup([string]$Path) {
    if (-not [IO.File]::Exists($Path)) { throw '未找到备份，请检查设备是否仍然连接。' }
    Start-Process explorer.exe -ArgumentList ('/select,"{0}"' -f $Path) -ErrorAction Stop
}

function SelectDeskPortFolder {
    Add-Type -AssemblyName System.Windows.Forms
    $picker = [Windows.Forms.FolderBrowserDialog]::new()
    try {
        $picker.Description = '选择换机位置，DeskPort 会写入本次备份和恢复入口。'
        if ($picker.ShowDialog() -eq 'OK') { return $picker.SelectedPath }
    } finally { $picker.Dispose() }
}

function ShowDeskPortWorkspace($Config,[string]$ConfigPath,[string]$OriginalHash,[string]$ToolScript) {
    $view = NewDeskPortWindow
    $local = ResolveContainedPath (Split-Path -Parent $PSScriptRoot) '恢复包'
    $state = @{Config=$Config; Hash=$OriginalHash; Worker=$null; Local=$local; Finished=$false}
    $view.Scope.Visibility = 'Visible'
    $view.DestinationCard.Visibility = 'Visible'
    $view.Destination.Add_SelectionChanged({
        $choice = $view.Destination.SelectedItem
        $view.Primary.IsEnabled = $state.HasItems -and $null -ne $choice
        if ($state.CanSend) {
            $view.Primary.Content = switch ($choice.Kind) {
                'Local'  { '打开备份位置并完成' }
                'USB'    { '发送到 U 盘并完成' }
                'Folder' { '选择位置并发送' }
                default  { '请选择保存位置' }
            }
            if ($choice.Kind -eq 'Local') {
                $view.Summary.Text = $state.LocalInstructions
                $view.Hint.Text = '也可以在上方选择移动设备，直接发送本次备份。'
            } elseif ($choice) {
                $view.Summary.Text = '发送完成后，将设备接入新电脑，双击「恢复工作环境.wsf」。请保留旁边的 DeskPortData 文件夹。'
                $view.Hint.Text = '仅发送本次备份。请等备份位置打开后再安全弹出设备。'
            }
            return
        }
        switch ($choice.Kind) {
            'USB' {
                $view.Primary.Content = '开始迁移'
                $view.Hint.Text = '请关闭相关软件。迁移完成前，请勿拔出设备。'
            }
            'Local' {
                $view.Primary.Content = '备份到本机'
                $view.Hint.Text = '只复制一个文件到新电脑，双击即可预览恢复。请先关闭相关软件。'
            }
            'Folder' {
                $view.Primary.Content = '选择位置并迁移'
                $view.Hint.Text = '将恢复入口和数据文件夹一起写入所选位置，适合直接连接新电脑的移动硬盘。'
            }
            'Iso' {
                $view.Primary.Content = '导出 ISO'
                $view.Hint.Text = '双击镜像后，打开里面的「开始恢复.wsf」。'
            }
            'Zip' {
                $view.Primary.Content = '导出 ZIP'
                $view.Hint.Text = '适合离线归档。使用时需全部解压，再打开「开始恢复.wsf」。'
            }
        }
    })
    UpdateDeskPortScope $view $state
    UpdateDeskPortDestinations $view $state @(GetDeskPortDrives)
    $view.Scope.Add_Click({
        try {
            $draft = ConvertTo-Json -InputObject $state.Config -Depth 100 | ConvertFrom-Json
            if (ShowDeskPortScope $draft $view.Window) {
                $state.Hash = SaveMigrationSettings $draft $ConfigPath $state.Hash
                $state.Config = $draft
                UpdateDeskPortScope $view $state
            }
        } catch { $view.Notice.Text = $_.Exception.Message }
    })
    $view.Window.Add_Closing({ param($sender,$eventArgs) if ($state.Worker) { $eventArgs.Cancel = $true } })
    $view.Primary.Add_Click({
        if ($state.Worker) { return }
        try {
            $choice = $view.Destination.SelectedItem
            if ($state.Finished -and (-not $state.CanSend -or $choice.Kind -eq 'Local')) {
                OpenDeskPortBackup $state.OutputPath
                $view.Window.Close()
                return
            }
            if (-not $choice) { throw '请选择保存位置。' }
            if (-not $state.CanSend -and (Get-FileHash -LiteralPath $ConfigPath).Hash -ne $state.Hash) { throw '迁移范围已在其他窗口修改，请重新打开。' }
            if ($choice.Kind -eq 'USB' -and -not (GetDeskPortDrives | Where-Object { $_.Path -eq $choice.Path -and $_.Volume -eq $choice.Volume })) {
                throw '设备已变化，请重新选择。'
            }
            $destination = $choice.Path
            if ($choice.Kind -eq 'Folder') {
                $state.Choosing = $true
                try { $destination = SelectDeskPortFolder } finally { $state.Choosing = $false }
                if (-not $destination) { return }
            }
            if ($choice.Kind -in 'Local','Iso') { [void][IO.Directory]::CreateDirectory($destination) }
            $state.Worker = [PowerShell]::Create()
            $json = ConvertTo-Json -InputObject $state.Config -Depth 100
            [void]$state.Worker.AddCommand($ToolScript).AddParameter('Mode','Package').AddParameter('PackageConfigJson',$json)
            if ($choice.Kind -eq 'Local') { [void]$state.Worker.AddParameter('SingleFile',$true) }
            if ($choice.Kind -eq 'Iso') { [void]$state.Worker.AddParameter('IsoImage',$true) }
            if ($state.CanSend) { [void]$state.Worker.AddParameter('BackupSet',$state.BackupSet) }
            if ($choice.Kind -ne 'Zip') { [void]$state.Worker.AddParameter('PortableRoot',$destination) }
            $state.Invocation = $state.Worker.BeginInvoke()
            $view.Primary.IsEnabled = $false
            $view.Scope.IsEnabled = $false
            $view.Destination.IsEnabled = $false
            $view.Busy.Visibility = 'Visible'
            $view.Notice.Text = ''
            $view.Primary.Content = if ($state.CanSend) { '正在发送备份…' } else { '正在备份配置…' }
        } catch {
            if ($state.Worker) { $state.Worker.Dispose(); $state.Worker = $null }
            $view.Notice.Text = $_.Exception.Message
        }
    })
    $timer = [Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [TimeSpan]::FromMilliseconds(350)
    $timer.Add_Tick({
        $worker = $state.Worker
        if (-not $worker) {
            if (-not $state.Choosing -and -not $view.Destination.IsDropDownOpen -and [DateTime]::Now -ge $state.NextScan) {
                $state.NextScan = [DateTime]::Now.AddSeconds(2)
                UpdateDeskPortDestinations $view $state @(GetDeskPortDrives)
            }
            return
        }
        $phase = $worker.Streams.Progress.ReadAll() | Where-Object RecordType -eq 'Processing' | Select-Object -Last 1
        if ($phase) { $view.Primary.Content = $phase.StatusDescription + '…' }
        if (-not $state.Invocation.IsCompleted) { return }
        $openAfterSend = $false
        try {
            $output = @($worker.EndInvoke($state.Invocation))
            if ($worker.HadErrors -or $output.Count -ne 1 -or -not [IO.File]::Exists($output[0])) { throw '没有找到完成的备份，请重试。' }
            $sending = $state.CanSend
            $state.OutputPath = [string]$output[0]
            $choice = $view.Destination.SelectedItem
            $state.CanSend = $choice.Kind -eq 'Local'
            if ($state.CanSend) {
                $record = $worker.Streams.Information | Where-Object Tags -Contains 'DeskPort.BackupSet' | Select-Object -Last 1
                $state.BackupSet = [string]$record.MessageData
                if (-not $state.BackupSet) { throw '无法定位本次备份。' }
                $state.Drives = $null
                UpdateDeskPortDestinations $view $state @(GetDeskPortDrives)
            } else { $timer.Stop() }
            $view.Heading.Text = if ($state.CanSend) { '本地备份已完成' } else { '一切准备就绪' }
            $view.Subtitle.Text = '已检查文件完整性，请妥善保管备份。'
            $view.Scope.Visibility = 'Collapsed'
            if (-not $state.CanSend) { $view.DestinationCard.Visibility = 'Collapsed' }
            $view.Label.Text = '接下来'
            $view.Summary.Text = switch ($choice.Kind) {
                'USB' { '安全弹出 U 盘，插入新电脑，双击「恢复工作环境.wsf」。' }
                'Local' {
                    $name = [IO.Path]::GetFileName($state.OutputPath)
                    "只复制「$name」到新电脑，双击即可预览。确认后点击「一键恢复」。"
                }
                'Iso' { "将「$([IO.Path]::GetFileName($state.OutputPath))」复制到新电脑。双击打开，再双击里面的「开始恢复.wsf」。" }
                'Folder' { '发送成功。请在新电脑上双击「恢复工作环境.wsf」。' }
                'Zip' { '将 ZIP 复制到新电脑，全部解压后双击「开始恢复.wsf」。' }
            }
            if ($state.CanSend) { $state.LocalInstructions = $view.Summary.Text }
            $state.Finished = $true
            $view.Primary.Content = '打开备份位置并完成'
            $openAfterSend = $sending
        } catch {
            $view.Notice.Text = if ($worker.Streams.Error.Count) { $worker.Streams.Error[0].Exception.Message } else { $_.Exception.GetBaseException().Message }
            $view.Primary.Content = '重试'
        } finally {
            $worker.Dispose()
            $state.Worker = $null
            $view.Busy.Visibility = 'Collapsed'
            $view.Primary.IsEnabled = $true
            $view.Scope.IsEnabled = $true
            $view.Destination.IsEnabled = $true
        }
        if ($openAfterSend) {
            try {
                OpenDeskPortBackup $state.OutputPath
                $view.Window.Close()
            } catch { $view.Notice.Text = $_.Exception.Message }
        }
    })
    try {
        $timer.Start()
        [void]$view.Window.ShowDialog()
    } finally {
        $timer.Stop()
        if ($state.Worker) { $state.Worker.Dispose() }
    }
}
