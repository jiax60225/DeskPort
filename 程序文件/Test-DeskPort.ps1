#requires -Version 5.1
param([switch]$KeepScreenshots)
$ErrorActionPreference='Stop'
$project = Split-Path -Parent $PSScriptRoot
$testPath = Join-Path $project ('.tmp\deskport-ui-' + [guid]::NewGuid().ToString('N'))
$program = Join-Path $testPath '程序文件'
$profileRoot = Join-Path $testPath 'profile'
[void][IO.Directory]::CreateDirectory((Join-Path $program 'config'))
[void][IO.Directory]::CreateDirectory($profileRoot)
$originalProfile = $env:USERPROFILE
$originalApp = $env:APPDATA
$originalLocal = $env:LOCALAPPDATA
try {
    $env:USERPROFILE = $profileRoot
    $env:APPDATA = Join-Path $profileRoot 'app'
    $env:LOCALAPPDATA = Join-Path $profileRoot 'local'
    [IO.File]::WriteAllText((Join-Path $profileRoot '.gitignore_global'),'example')
    Get-ChildItem -LiteralPath $PSScriptRoot -File | Where-Object Extension -in '.ps1','.xaml','.in' | Copy-Item -Destination $program
    Copy-Item -LiteralPath (Join-Path $project 'DeskPort.wsf') -Destination $testPath
    $configPath = Join-Path $program 'config\migration.json'
    $json = '{"modules":{"git":{"enabled":true,"items":{"ignore":{"backup":true,"restore":true}}}}}'
    Set-Content -LiteralPath $configPath -Encoding UTF8 -Value $json
    $SoftwarePath = Join-Path $program 'config\software.json'
    Set-Content -LiteralPath $SoftwarePath -Value '{"packages":[]}' -Encoding UTF8
    $tool = Join-Path $program 'DeskPort.ps1'
    $tokens=$null; $errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile($tool,[ref]$tokens,[ref]$errors)
    foreach ($stmt in $ast.EndBlock.Statements) {
        if ($stmt -is [Management.Automation.Language.FunctionDefinitionAst] -or
            ($stmt -is [Management.Automation.Language.AssignmentStatementAst] -and $stmt.Left.Extent.Text -in '$privateFiles','$privateDirectories')) {
            . ([scriptblock]::Create($stmt.Extent.Text))
        }
    }
    . (Join-Path $program 'MigrationUI.ps1')
    . (Join-Path $program 'MigrationSettings.ps1')
    $newWindow = (Get-Command NewDeskPortWindow).ScriptBlock
    function GetDeskPortDrives { if ($script:media) { $script:media } }
    function OpenDeskPortBackup([string]$Path) {
        if (-not [IO.File]::Exists($Path)) { throw 'Missing output.' }
        $script:opened = $Path
    }
    function SelectDeskPortFolder { return $null }
    function SelectCustomSetting([string]$Kind) {
        $sample = Join-Path $env:APPDATA 'ExampleEditor'
        [void][IO.Directory]::CreateDirectory($sample)
        if ($Kind -eq 'File') {
            $sample = Join-Path $sample 'layout.ini'
            [IO.File]::WriteAllText($sample,'example layout')
        }
        return $sample
    }
    function SaveView($v,$name) {
        if (-not $KeepScreenshots) { return }
        $v.Window.UpdateLayout()
        $root = $v.Window.Content
        $bounds = [Windows.Rect]::new(0,0,$root.ActualWidth,$root.ActualHeight)
        $drawing = [Windows.Media.DrawingVisual]::new()
        $context = $drawing.RenderOpen()
        $context.DrawRectangle($v.Window.Background,$null,$bounds)
        $context.DrawRectangle([Windows.Media.VisualBrush]::new($root),$null,$bounds)
        $context.Close()
        $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new($bounds.Width,$bounds.Height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
        $bitmap.Render($drawing)
        $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
        $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
        $stream = [IO.File]::Create((Join-Path $testPath "$name.png"))
        try { $encoder.Save($stream) } finally { $stream.Dispose() }
    }
    function NewDeskPortWindow {
        $v = & $newWindow
        $v.Window.WindowStartupLocation = 'Manual'
        $v.Window.Left = -10000
        $v.Window.ShowInTaskbar = $false
        $v.Window.Add_ContentRendered({
            try {
                if ($script:page -eq 'scope') {
                    $first = $view.Window.FindName('ScopeList').Children[0].Child
                    $first.IsExpanded = $true
                    $check = $first.Content.Children[0].Children[0]
                    $check.IsChecked = $false
                    $check.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    $view.Actions.Children[1].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    $cards = $view.Window.FindName('ScopeList')
                    if ($cards.Children.Count -ne 2) { throw 'Missing custom card.' }
                    SaveView $view 'custom'
                    $remove = $cards.Children[0].Child.Children[0].Children[0]
                    $remove.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    if ($cards.Children.Count -ne 1 -or @($draft.modules.PSObject.Properties).Count -ne 1) { throw 'Custom rule removal failed.' }
                }
                if ($script:page -eq 'addFile') {
                    $view.Actions.Children[0].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    $rowPanel = $view.Window.FindName('ScopeList').Children[0].Child.Children[0]
                    $rowPanel.Children[2].Text = '示例编辑器'
                    $view.Primary.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    return
                }
                SaveView $view $script:page
                if ($script:page -eq 'home') {
                    if ($view.Primary.Content -ne '备份到本机' -or -not $view.Primary.IsEnabled) { throw 'No local backup choice.' }
                    $view.Primary.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                } else { $view.Window.Close() }
            } catch { $script:problem = $_; $view.Window.Close() }
        })
        return $v
    }
    $script:problem=$null
    $script:success=$false
    $script:page='scope'
    $draft = $json | ConvertFrom-Json
    if ((ShowDeskPortScope $draft) -or $draft.modules.git.items.ignore.restore -or -not $draft.modules.git.items.ignore.backup) {
        throw 'Scope edit did not isolate the restore flag, or close saved it.'
    }
    if ($script:problem) { throw $script:problem }
    $script:page='addFile'
    $draft = $json | ConvertFrom-Json
    if (-not (ShowDeskPortScope $draft)) { throw 'Failed to confirm custom file.' }
    $draftPath = Join-Path $testPath 'saved.json'
    Copy-Item -LiteralPath $configPath -Destination $draftPath
    [void](SaveMigrationSettings $draft $draftPath (Get-FileHash -LiteralPath $draftPath).Hash)
    $saved = Get-Content -LiteralPath $draftPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $panel = NewDeskPortWindow
    UpdateDeskPortScope $panel @{Config=$saved}
    if ($panel.Summary.Text -notlike '*示例编辑器*') { throw 'New custom name missing after save.' }
    $panel.Window.Close()
    $script:page='home'
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Add-Type -AssemblyName PresentationFramework
    $probe = [Windows.Threading.DispatcherTimer]::new()
    $probe.Interval=[TimeSpan]::FromMilliseconds(150)
    $probe.Add_Tick({
        if ($view.Notice.Text -or $watch.Elapsed.TotalSeconds -gt 25) {
            $probe.Stop()
            $script:problem = 'Backup or send failed: ' + $view.Notice.Text
            $view.Window.Close()
            return
        }
        if (-not $state.Finished -or $state.Worker) { return }
        try {
            if ($view.Actions.Children.Count -or $view.Primary.Content -ne '打开备份位置并完成') { throw 'Expected one combined action.' }
            if ($state.OutputPath -notlike '*.wsf' -or $view.Summary.Text -notlike '*只复制*') { throw 'Missing WSF instructions.' }
            SaveView $view 'done'
            $view.Destination.SelectedItem = $view.Destination.Items | Where-Object Kind -eq 'Folder'
            $view.Primary.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            if (-not $view.Window.IsVisible -or $state.Worker) { throw 'Cancelled folder selection did not preserve the backup.' }
            $script:sentName = $state.BackupSet
            [IO.File]::WriteAllText((Join-Path $profileRoot '.gitignore_global'),'changed after backup')
            $script:media = [pscustomobject]@{Kind='USB'; Path=(Join-Path $testPath 'USB'); Label='测试 U 盘'; Volume='test'}
            [void][IO.Directory]::CreateDirectory($script:media.Path)
            UpdateDeskPortDestinations $view $state @($script:media)
            $view.Destination.SelectedIndex = 0
            if ($view.Primary.Content -ne '发送到 U 盘并完成') { throw 'No send action after connecting media.' }
            if ($view.Summary.Text -notlike '*DeskPortData*') { throw 'USB instructions should preserve the data folder.' }
            SaveView $view 'send'
            $view.Primary.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            $script:success = $true
        } catch { $script:problem = $_; $view.Window.Close() }
    })
    $probe.Start()
    try { ShowDeskPortWorkspace ($json | ConvertFrom-Json) $configPath (Get-FileHash -LiteralPath $configPath).Hash $tool }
    finally { $probe.Stop() }
    if ($script:problem) { throw $script:problem }
    if (-not $script:success) { throw 'Backup never completed.' }
    $sent = @(Get-ChildItem -LiteralPath $script:media.Path -Recurse -File -Filter '.gitignore_global')
    if ($script:opened -ne (Join-Path $script:media.Path '恢复工作环境.wsf') -or $sent.Count -ne 1 -or
        [IO.File]::ReadAllText($sent[0].FullName) -ne 'example' -or
        -not (Test-Path -LiteralPath (Join-Path $script:media.Path "DeskPortData\$script:sentName\ready"))) {
        throw 'The sent copy did not match the original local backup.'
    }
    # A second local run exercises the default combined open-and-close action.
    $destination = $script:media.Path
    $script:media = $null
    $script:opened = $null
    $large = [byte[]]::new(1MB)
    [Random]::new(5).NextBytes($large)
    [IO.File]::WriteAllBytes((Join-Path $profileRoot '.gitignore_global'),$large)
    $watch.Restart()
    $finish = [Windows.Threading.DispatcherTimer]::new()
    $finish.Interval = [TimeSpan]::FromMilliseconds(150)
    $finish.Add_Tick({
        if ($view.Notice.Text -or $watch.Elapsed.TotalSeconds -gt 25) {
            $script:problem = 'Cannot finish: ' + $view.Notice.Text
            $view.Window.Close()
        } elseif ($state.Finished) {
            if ($view.Summary.Text -notlike '*随迁.js*双击*一键恢复*') { $script:problem = 'Missing direct restore instructions.' }
            SaveView $view 'script'
            $view.Primary.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            if ($view.Window.IsVisible) { $script:problem = 'The single action did not close the window.'; $view.Window.Close() }
        }
    })
    $finish.Start()
    try { ShowDeskPortWorkspace ($json | ConvertFrom-Json) $configPath (Get-FileHash -LiteralPath $configPath).Hash $tool }
    finally { $finish.Stop() }
    if ($script:problem) { throw $script:problem }
    if ($script:opened -ne (Join-Path $testPath '恢复包\随迁.js')) { throw 'Wrong backup location.' }
    $panel = NewDeskPortWindow
    $selection = @{Local=$testPath}
    $usbA = [pscustomobject]@{Label='U 盘 A'; Kind='USB'; Path='A:\'; Volume='A'}
    $usbB = [pscustomobject]@{Label='U 盘 B'; Kind='USB'; Path='B:\'; Volume='B'}
    UpdateDeskPortDestinations $panel $selection @($usbA,$usbB)
    if ($panel.Destination.SelectedItem -or $panel.Primary.IsEnabled) { throw 'Ambiguous USB selection.' }
    $panel.Destination.SelectedIndex = 0
    UpdateDeskPortDestinations $panel $selection @($usbB)
    if ($panel.Destination.SelectedItem) { throw 'Unexpected switch after disconnect.' }
    $panel.Window.Close()
    $runtime = Get-ChildItem -LiteralPath (Join-Path $destination 'DeskPortData') -Directory | Select-Object -First 1
    if (-not (Test-Path -LiteralPath (Join-Path $destination '恢复工作环境.wsf')) -or
        -not (Get-ChildItem -LiteralPath $runtime.FullName -Recurse -File -Filter '.gitignore_global')) { throw 'Missing entry or Git sample.' }
    $newWindow = & { . (Join-Path $runtime.FullName 'MigrationUI.ps1'); return (Get-Command NewDeskPortWindow).ScriptBlock }
    $script:page = 'preview'
    $row = [pscustomobject]@{module='git';item='ignore';kind='File';target='example';status='restored';filesRestored=1;filesUnchanged=0;filesFailed=0}
    $script:Cfg=$saved
    $key=($saved.modules.PSObject.Properties | Where-Object Name -like 'custom_*').Name
    $custom=[pscustomobject]@{module=$key;item='settings';kind='File';target='C:\Users\New\AppData\Roaming\ExampleEditor\layout.ini'}
    $answer = ConfirmMigrationRestore @($row,$custom) @() '2026-12-12 08:30' '' '' @() 'OLD-PC'
    if ($answer.decision -ne 'Cancel') { throw 'Window close did not cancel.' }
    $script:page = 'result'
    ShowMigrationResult @($row) '' '' ''
    if ($script:problem) { throw $script:problem }
    Write-Host 'PASS: WPF custom file, folder, rename, removal, WSF and JS, single action, folder cancellation, USB send of unchanged snapshot, restore preview and result.'
} finally {
    $env:USERPROFILE=$originalProfile
    $env:APPDATA=$originalApp
    $env:LOCALAPPDATA=$originalLocal
    if ($KeepScreenshots) { Write-Host $testPath }
    else {
        $resolved = (Resolve-Path -LiteralPath $testPath).Path
        if ((Split-Path -Parent $resolved) -eq (Join-Path $project '.tmp') -and (Split-Path -Leaf $resolved) -match '^deskport-ui-[a-f0-9]{32}$') {
            Remove-Item -LiteralPath $resolved -Force -Recurse
        }
    }
}
