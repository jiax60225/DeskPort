#requires -Version 5.1
$ErrorActionPreference = 'Stop'

function Assert-Condition([bool]$Condition,[string]$Message) {
    if (-not $Condition) { throw $Message }
}

foreach ($script in Get-ChildItem -LiteralPath $PSScriptRoot -File -Filter '*.ps1') {
    $tokens = $null
    $errors = $null
    $parsed = [Management.Automation.Language.Parser]::ParseFile($script.FullName,[ref]$tokens,[ref]$errors)
    if ($errors) { throw ($errors -join [Environment]::NewLine) }
    if ($script.Name -eq 'DeskPort.ps1') { $engine = $parsed }
}
foreach ($statement in $engine.EndBlock.Statements) {
    if ($statement -is [Management.Automation.Language.FunctionDefinitionAst] -or
        ($statement -is [Management.Automation.Language.AssignmentStatementAst] -and
        $statement.Left.Extent.Text -in '$privateFiles','$privateDirectories')) {
        . ([scriptblock]::Create($statement.Extent.Text))
    }
}

$Base = $PSScriptRoot
$Mode = 'Import'
$Gui = $true
$workspace = Split-Path -Parent $Base
$temporaryRoot = ResolveContainedPath $workspace '.tmp'
$fixture = ResolveContainedPath $temporaryRoot ('test-deskport-engine-' + [Guid]::NewGuid().ToString('N'))
$originalLocalAppData = $env:LOCALAPPDATA
$originalAppData = $env:APPDATA
$originalDBeaverData = $env:DBEAVER_DATA
$originalDBeaverWorkspace = $env:DBEAVER_WORKSPACE
$originalUserProfile = $env:USERPROFILE
. (Join-Path $Base 'MigrationTargets.ps1')
. (Join-Path $Base 'MigrationUI.ps1')

function ConfirmMigrationRestore($Plan,$Skipped,[string]$BackupLabel,[string]$JdkDetails,[string]$PowerShellDetails,$InstallResults,[string]$SourceComputer) {
    $script:previewLabel = $BackupLabel
    $script:previewSource = $SourceComputer
    $script:previewPlan = $Plan
    $script:previewSkipped = $Skipped
    $script:previewJdk = $JdkDetails
    $script:previewPowerShell = $PowerShellDetails
    $script:previewCalls++
    if ($script:retryInstallResults -and -not $InstallResults) {
        return [pscustomobject]@{decision='Retry';installResults=$script:retryInstallResults}
    }
    $script:previewInstallResults = $InstallResults
    return [pscustomobject]@{decision=$script:decision}
}
function ShowMigrationResult($Report,$ReportDir,$Snapshot,$ReportError) {
    $script:result = $Report
    $script:reportDir = $ReportDir
    $script:snapshot = $Snapshot
    $script:reportError = $ReportError
}
function winget {
    $script:installAttempts += $args[2]
    $global:LASTEXITCODE = if ($args[2] -eq 'Apache.Maven') { 7 } else { 0 }
}
function Read-Host { 'ROLLBACK' }

function Write-TestManifest($Set,$Manifest) {
    $hashFile = Join-Path $Set 'sha256.json'
    ConvertTo-Json -InputObject $Manifest -Depth 6 | Set-Content -LiteralPath (Join-Path $Set 'manifest.json') -Encoding UTF8
    $hashes = @(GetBackupFiles $Set | Where-Object FullName -ne $hashFile | ForEach-Object {
        @{file=$_.FullName.Substring($Set.Length + 1);sha256=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash}
    })
    ConvertTo-Json -InputObject $hashes | Set-Content -LiteralPath $hashFile -Encoding UTF8
}

[void][IO.Directory]::CreateDirectory($fixture)
try {
    $env:LOCALAPPDATA = Join-Path $fixture 'local'
    $env:USERPROFILE = Join-Path $fixture 'user'
    $env:APPDATA = Join-Path $fixture 'roaming'
    $env:DBEAVER_DATA = $null
    $env:DBEAVER_WORKSPACE = $null
    $ConfigPath = Join-Path $fixture 'migration.json'
    $SoftwarePath = Join-Path $fixture 'software.json'
    @{packages=@(
        @{id='Git.Git';name='Git';enabled=$true}
        @{id='Apache.Maven';name='Maven';enabled=$true}
        @{id='DBeaver.DBeaver';name='DBeaver';enabled=$false}
        @{id='JetBrains.IntelliJIDEA.Community';name='IDEA';enabled='true'}
    )} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $SoftwarePath -Encoding UTF8
    $missingRows = @(
        [pscustomobject]@{module='git';missingSoftware=$true}
        [pscustomobject]@{module='dbeaver';missingSoftware=$true}
        [pscustomobject]@{module='idea';missingSoftware=$true}
        [pscustomobject]@{module='maven';missingSoftware=$false}
    )
    $missingPackages = @(GetMissingSoftwarePackages $missingRows)
    Assert-Condition ($missingPackages.Count -eq 1 -and $missingPackages[0].id -eq 'Git.Git') 'The optional installer included an unrelated or disabled package.'
    $ideaRecord = [pscustomobject]@{module='idea';item='settings';portablePath='%APPDATA%\JetBrains\IntelliJIdea2025.1\options'}
    $missingIdea = MatchMigrationTarget $ideaRecord @{idea=@()}
    $multipleIdea = MatchMigrationTarget $ideaRecord @{idea=@('IntelliJIdea2025.2','IntelliJIdea2026.1')}
    $manualIdea = MatchMigrationTarget $ideaRecord @{idea=@('IntelliJIdea2026.1')}
    Assert-Condition ($missingIdea.missingSoftware -and -not $multipleIdea.missingSoftware -and
        $manualIdea.manualImport -and -not $manualIdea.missingSoftware) 'The preview misclassified an IDEA version mismatch as missing software.'
    $testConfig = @{modules=@{
        powershell=@{enabled=$true;items=@{scripts=@{restore=$true};profile=@{restore=$true}}}
        dbeaver=@{enabled=$true;items=@{sqlScripts=@{restore=$true};uiSettings=@{restore=$true}}}
    }}
    ConvertTo-Json $testConfig -Depth 10 | Set-Content -LiteralPath $ConfigPath -Encoding UTF8
    function BackupRoot { Join-Path $fixture 'transfer' }
    $published = Join-Path (BackupRoot) 'OfficeBackup_20260101_000000_000'
    $incomplete = Join-Path (BackupRoot) 'DeskPortBackup_20260102_000000_000'
    $sourceFolder = Join-Path $published 'payload\scripts'
    $targetFolder = Join-Path $env:USERPROFILE 'settings'
    New-Item -ItemType Directory -Path $env:LOCALAPPDATA,$incomplete,$targetFolder,(Join-Path $sourceFolder 'empty'),(Join-Path $sourceFolder '.ssh') -Force | Out-Null
    $sourceFiles = @{'same-time.txt'='new';'untouched.txt'='same';'added.txt'='added';'edited-later.txt'='restored';'failed.txt'='attempted';'changed-snapshot.txt'='updated';'.env.local'='excluded';'00-unreadable.txt'='attempted';'01-snapshot-fails.txt'='attempted'}
    $targetFiles = @{'same-time.txt'='old';'untouched.txt'='same';'edited-later.txt'='original';'failed.txt'='keep';'changed-snapshot.txt'='original';'local-only.txt'='keep';'00-unreadable.txt'='keep';'01-snapshot-fails.txt'='keep'}
    foreach ($name in $sourceFiles.Keys) { [IO.File]::WriteAllText((Join-Path $sourceFolder $name),$sourceFiles[$name]) }
    foreach ($name in $targetFiles.Keys) { [IO.File]::WriteAllText((Join-Path $targetFolder $name),$targetFiles[$name]) }
    $stamp = [DateTime]::new(2026,1,1,0,0,0,[DateTimeKind]::Utc)
    foreach ($folder in $sourceFolder,$targetFolder) { [IO.File]::SetLastWriteTimeUtc((Join-Path $folder 'same-time.txt'),$stamp) }
    [IO.File]::WriteAllText((Join-Path $sourceFolder '.ssh\fixture.txt'),'excluded')
    [IO.File]::WriteAllText((Join-Path $published 'payload\profile.ps1'),'# restored profile')

    $manifest = @{
        formatVersion='2.0';createdAt='2026-01-01T00:00:00+08:00';sourceComputer=$env:COMPUTERNAME
        items=@(
            @{module='powershell';item='scripts';entryIndex=0;kind='Directory';canRestore=$true;portablePath='%USERPROFILE%\settings';payloadRelative='payload/scripts'}
            @{module='powershell';item='profile';entryIndex=0;kind='File';canRestore=$true;portablePath='%USERPROFILE%\profile.ps1';payloadRelative='payload/profile.ps1'}
        )
    }
    ConvertTo-Json $manifest -Depth 6 | Set-Content -LiteralPath (Join-Path $published 'manifest.json') -Encoding UTF8
    $hashes = @(GetBackupFiles $published | ForEach-Object {
        @{file=$_.FullName.Substring($published.Length + 1);sha256=(Get-FileHash -LiteralPath $_.FullName).Hash}
    })
    ConvertTo-Json -InputObject $hashes | Set-Content -LiteralPath (Join-Path $published 'sha256.json') -Encoding UTF8

    $packageProject = Join-Path $fixture 'app'
    $packageProgram = Join-Path $packageProject 'program'
    New-Item -ItemType Directory -Path (Join-Path $packageProgram 'config'),(Join-Path $packageProject '.tmp') -Force | Out-Null
    Get-ChildItem -LiteralPath $Base -File -Filter '*.ps1' | Copy-Item -Destination $packageProgram
    Copy-Item -LiteralPath (Join-Path $workspace 'DeskPort.wsf') -Destination $packageProject
    Copy-Item -LiteralPath (Join-Path $Base 'DeskPort.xaml'),(Join-Path $Base 'RestoreBackup.js.in') -Destination $packageProgram
    Copy-Item -LiteralPath $SoftwarePath -Destination (Join-Path $packageProgram 'config\software.json')
    $builder = Join-Path $packageProgram 'BuildRestorePackage.ps1'
    $configJson = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8
    $package = & $builder -SetPath $published -ConfigJson $configJson
    Assert-Condition ($package -eq (Join-Path $packageProject '恢复包\复制到新电脑.zip')) 'The current package is not a ZIP.'
    $packageHash = (Get-FileHash -LiteralPath $package).Hash
    $archive = [IO.Compression.ZipFile]::OpenRead($package)
    try {
        Assert-Condition ($null -ne $archive.GetEntry('开始恢复.wsf') -and
            $null -ne $archive.GetEntry('DeskPort/StartDeskPortGui.ps1') -and
            $null -ne $archive.GetEntry('DeskPort/DeskPort.ps1') -and
            $null -ne $archive.GetEntry('DeskPort/DeskPort.xaml') -and
            $null -eq $archive.GetEntry('Restore.exe') -and
            -not ($archive.Entries.FullName -match '\\')) 'The ZIP is missing its script entry points or contains nonstandard paths.'
    } finally { $archive.Dispose() }
    $expanded = Join-Path $packageProject '解压 迁移包'
    Expand-Archive -LiteralPath $package -DestinationPath $expanded
    $expandedSet = Join-Path $expanded ('DeskPort\transfer\' + (Split-Path -Leaf $published))
    Assert-Condition ((TestBackupSet $expandedSet) -eq (TestBackupSet $published) -and
        (Test-Path -LiteralPath (Join-Path $expandedSet 'payload\scripts\empty') -PathType Container)) 'The extracted ZIP lost verified content or empty directories.'
    $damaged = Join-Path $packageProject 'DeskPortBackup_20260102_000000_000'
    [void][IO.Directory]::CreateDirectory($damaged)
    [IO.File]::WriteAllText((Join-Path $damaged 'manifest.json'),'{}')
    ConvertTo-Json -InputObject @(@{file='manifest.json';sha256=('0' * 64)}) |
        Set-Content -LiteralPath (Join-Path $damaged 'sha256.json') -Encoding UTF8
    try { & $builder -SetPath $damaged -ConfigJson $configJson; throw 'A damaged backup replaced the verified ZIP.' }
    catch { if ($_.Exception.Message -notlike '*manifest.json*') { throw } }
    Assert-Condition ((Get-FileHash -LiteralPath $package).Hash -eq $packageHash) 'The rejected build changed the current ZIP.'
    Assert-Condition ((& $builder -SetPath $published -ConfigJson $configJson) -eq $package) 'Rebuild did not publish the ZIP.'
    $history = @(Get-ChildItem -LiteralPath (Join-Path $packageProject '恢复包\历史版本') -File -Filter '*.zip')
    Assert-Condition ($history.Count -eq 1 -and (Get-FileHash -LiteralPath $history[0].FullName).Hash -eq $packageHash) 'The original ZIP was not archived.'

    # The single file must validate without adjacent runtime files, even after a rename.
    $single = Join-Path $fixture '仅一份文件'
    [void][IO.Directory]::CreateDirectory($single)
    $one = & $builder -SetPath $published -ConfigJson $configJson -SingleFileRoot $single
    Assert-Condition ((Split-Path -Leaf $one) -eq '随迁.wsf' -and @(Get-ChildItem -LiteralPath $single -Force).Count -eq 1) 'Single-file output depends on extra files.'
    $isolated = Join-Path $fixture '新电脑'
    [void][IO.Directory]::CreateDirectory($isolated)
    $alone = Join-Path $isolated '我的配置.wsf'
    [IO.File]::Copy($one,$alone)
    $oldTemp=$env:TEMP; $oldTmp=$env:TMP
    try {
        $env:TEMP=$fixture; $env:TMP=$fixture
        & "$env:WINDIR\System32\cscript.exe" //B //NoLogo $alone /verify
        Assert-Condition ($LASTEXITCODE -eq 0) 'Isolated WSF verification failed.'
        $broken=[IO.File]::ReadAllText($alone).Replace('id="Archive">UEs','id="Archive">AEs')
        Assert-Condition ($broken -ne [IO.File]::ReadAllText($alone)) 'Expected an embedded ZIP.'
        [IO.File]::WriteAllText($alone,$broken)
        & "$env:WINDIR\System32\cscript.exe" //B //NoLogo $alone /verify
        Assert-Condition ($LASTEXITCODE -ne 0) 'Corrupt single-file backup was accepted.'
    } finally { $env:TEMP=$oldTemp; $env:TMP=$oldTmp }
    $originalSingleHash=(Get-FileHash -LiteralPath $one).Hash
    $secondSingle = & $builder -SetPath $published -ConfigJson $configJson -SingleFileRoot $single
    Assert-Condition ((Split-Path -Leaf $secondSingle) -eq '随迁2.wsf' -and (Get-FileHash -LiteralPath $one).Hash -eq $originalSingleHash) 'Existing single-file backup was replaced.'
    . (Join-Path $packageProgram 'SingleFile.ps1')
    $large = Join-Path $fixture 'DeskPortBackup_20260201_000000_000'
    Copy-Item -LiteralPath $published -Destination $large -Recurse -Force
    $bytes = [byte[]]::new(1MB)
    [Random]::new(123).NextBytes($bytes)
    [IO.File]::WriteAllBytes((Join-Path $large 'payload\scripts\large.bin'),$bytes)
    $nested = 'payload\scripts\plugins\entry8\lib\runtimes\win-arm64\native\layout.xml'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent (Join-Path $large $nested)))
    [IO.File]::WriteAllText((Join-Path $large $nested),'<settings/>')
    Write-TestManifest $large $manifest
    $scriptFile = & $builder -SetPath $large -ConfigJson $configJson -SingleFileRoot $single
    Assert-Condition ((Split-Path -Leaf $scriptFile) -eq '随迁.js' -and (Get-Item -LiteralPath $scriptFile).Length -gt 1MB) 'Large backups must open directly.'
    $direct = Join-Path $fixture '单独复制'
    [void][IO.Directory]::CreateDirectory($direct)
    $copy = Join-Path $direct '我的设置 01.js'
    [IO.File]::Copy($scriptFile,$copy)
    $before = (Get-FileHash -LiteralPath $copy).Hash
    try {
        # Reproduce a deep plug-in path in a long user temp directory.
        $suffix = "\DeskPort-0123456789abcdef\DeskPort\transfer\$(Split-Path -Leaf $large)\$nested"
        $tempRoot = Join-Path $fixture ('t' * [Math]::Max(1,248 - $suffix.Length - $fixture.Length - 1))
        [void][IO.Directory]::CreateDirectory($tempRoot)
        $env:TEMP=$tempRoot; $env:TMP=$tempRoot
        & cscript.exe //B //NoLogo $copy /verify | Out-Null
        Assert-Condition ($LASTEXITCODE -eq 0 -and (Get-FileHash -LiteralPath $copy).Hash -eq $before) 'Standalone JS verification failed.'
        $content = [IO.File]::ReadAllText($copy)
        $broken = $content.Replace("//DeskPortArchive`r`n//UEs","//DeskPortArchive`r`n//AEs")
        Assert-Condition ($broken -ne $content) 'No embedded archive.'
        [IO.File]::WriteAllText($copy,$broken,[Text.Encoding]::ASCII)
        & cscript.exe //B //NoLogo $copy /verify | Out-Null
        Assert-Condition ($LASTEXITCODE -eq 2) 'Corrupt JS backup did not fail SHA-256 verification.'
        Assert-Condition (-not (Get-ChildItem -LiteralPath $tempRoot -Directory -Filter 'DeskPort-*')) 'JS temporary extraction left behind.'
        Assert-Condition (@(Get-ChildItem -LiteralPath $direct -Force).Count -eq 1) 'JS required adjacent files.'
    } finally { $env:TEMP=$oldTemp; $env:TMP=$oldTmp }
    $iso = & $builder -SetPath $large -ConfigJson $configJson -SingleFileRoot $single -IsoImage
    Assert-Condition ($iso -like '*.iso' -and (Get-Item -LiteralPath $iso).Length -gt 1MB) 'Large archive was truncated.'
    $other = Join-Path $fixture '新电脑 大备份'
    [void][IO.Directory]::CreateDirectory($other)
    $moved = Join-Path $other '我的设置.iso'
    [IO.File]::Copy($iso,$moved)
    $verifyImage = Join-Path $fixture 'read-image'
    [void][IO.Directory]::CreateDirectory($verifyImage)
    & "$env:WINDIR\System32\tar.exe" -xf $moved -C $verifyImage
    $largeCopy = Join-Path $verifyImage ('DeskPort\transfer\' + (Split-Path -Leaf $large))
    Assert-Condition ($LASTEXITCODE -eq 0 -and [IO.File]::Exists((Join-Path $verifyImage '开始恢复.wsf')) -and
        (TestBackupSet $largeCopy) -eq (TestBackupSet $large) -and
        (Get-FileHash -LiteralPath (Join-Path $largeCopy 'sha256.json')).Hash -eq (Get-FileHash -LiteralPath (Join-Path $large 'sha256.json')).Hash) 'Large single-file verification failed.'
    $data = [IO.File]::ReadAllBytes($moved)
    $data[500KB] = $data[500KB] -bxor 1
    [IO.File]::WriteAllBytes($moved,$data)
    try { TestDeskPortImage $moved $verifyImage (Join-Path $fixture 'broken-image') (Split-Path -Leaf $large); throw 'Corrupt image was accepted.' }
    catch { if ($_.Exception.Message -notmatch 'SHA-256') { throw } }
    Write-Host 'PASS: small WSF, standalone JS and optional ISO verification, isolation, rename, tampering and conflict.'

    # Portable output uses the same runtime as ZIP but must open directly from the target.
    $device = Join-Path $fixture '模拟 U 盘'
    [void][IO.Directory]::CreateDirectory($device)
    $launcher = Join-Path $device '恢复工作环境.wsf'
    [IO.File]::WriteAllText($launcher,'user file')
    try { & $builder -SetPath $published -ConfigJson $configJson -PortableRoot $device; throw 'Unexpected launcher replacement.' }
    catch { if ($_.Exception.Message -notlike '*已有不同*') { throw } }
    Assert-Condition ([IO.File]::ReadAllText($launcher) -eq 'user file') 'A foreign launcher was changed.'
    $device = Join-Path $fixture '空白 U 盘'
    [void][IO.Directory]::CreateDirectory($device)
    $launcher = & $builder -SetPath $published -ConfigJson $configJson -PortableRoot $device
    $publishedName = Split-Path -Leaf $published
    $runtime = Join-Path $device 'DeskPortData\DeskPortBackup_20260101_000000_000'
    $portableSet = Join-Path $runtime "transfer\$publishedName"
    Assert-Condition ($launcher -eq (Join-Path $device '恢复工作环境.wsf') -and
        (Get-FileHash -LiteralPath $launcher).Hash -eq (Get-FileHash -LiteralPath (Join-Path $workspace 'DeskPort.wsf')).Hash -and
        (TestBackupSet $portableSet) -eq (TestBackupSet $published) -and
        (Test-Path -LiteralPath (Join-Path $runtime 'DeskPort.xaml')) -and
        (Test-Path -LiteralPath (Join-Path $runtime 'StartDeskPortGui.ps1')) -and
        (Test-Path -LiteralPath (Join-Path $portableSet 'payload\scripts\empty') -PathType Container) -and
        -not (Get-ChildItem -LiteralPath $device -Recurse -Filter '*.zip')) 'The portable copy is incomplete.'
    try { & $builder -SetPath $published -ConfigJson $configJson -PortableRoot $device; throw 'Duplicate publish accepted.' }
    catch { if ($_.Exception.Message -notlike '*相同或更新*') { throw } }
    try { & $builder -SetPath $damaged -ConfigJson $configJson -PortableRoot $device; throw 'Damaged backup accepted.' }
    catch { if ($_.Exception.Message -notlike '*manifest.json*') { throw } }
    $nextSet = Join-Path $packageProject 'DeskPortBackup_20260103_000000_000'
    Copy-Item -LiteralPath $published -Destination $nextSet -Recurse
    $nextEntry = & $builder -SetPath $nextSet -ConfigJson $configJson -PortableRoot $device
    Assert-Condition ($nextEntry -eq $launcher -and (TestBackupSet $portableSet) -eq (TestBackupSet $published) -and
        @(Get-ChildItem -LiteralPath (Join-Path $device 'DeskPortData') -Directory).Count -eq 2) 'A later copy replaced a previous backup.'
    $active = Join-Path $device 'DeskPortData\DeskPortBackup_20260103_000000_000'
    Assert-Condition (Test-Path -LiteralPath (Join-Path $active 'ready')) 'Missing completion marker.'
    $interrupted = Join-Path $device 'DeskPortData\DeskPortBackup_20260104_000000_000'
    [void][IO.Directory]::CreateDirectory($interrupted)
    $legacyFolder = Join-Path $device 'DeskPortData\OfficeBackup_20260102_000000_000'
    [void][IO.Directory]::CreateDirectory($legacyFolder)
    [IO.File]::WriteAllText((Join-Path $legacyFolder 'ready'),'')
    [IO.File]::WriteAllText((Join-Path $legacyFolder 'StartOfficeSetupGui.ps1'),'exit 3')
    # Use a harmless stub to assert which version and mode the actual WSF launches.
    $probe = Join-Path $active 'StartDeskPortGui.ps1'
    Set-Content -LiteralPath $probe -Encoding UTF8 -Value 'param($Mode) Set-Content -LiteralPath (Join-Path $PSScriptRoot "mode.txt") -Value $Mode'
    & "$env:WINDIR\System32\cscript.exe" //NoLogo //B $launcher
    Assert-Condition ($LASTEXITCODE -eq 0 -and (Get-Content -LiteralPath (Join-Path $active 'mode.txt')) -eq 'Import') 'WSF did not select the newest completed version.'
    try { & $builder -SetPath $published -ConfigJson $configJson -PortableRoot (Join-Path $fixture 'unplugged'); throw 'Missing device recreated.' }
    catch { if ($_.Exception.Message -notlike '*保存位置不可用*') { throw } }
    Write-Host 'PASS: portable copy, missing media, damaged input, launcher conflict, multiple versions and ZIP independence.'

    $script:decision = 'Cancel'
    $script:previewCalls = 0
    $script:installAttempts = @()
    Restore -OneClick
    Assert-Condition ($script:previewLabel -eq '2026-01-01 00:00:00 +08:00') 'The preview did not select the latest completed backup.'
    Assert-Condition ($script:previewSource -eq $env:COMPUTERNAME) 'A matching source computer name did not reach migration preview.'
    $script:previewLabel = $null
    Restore $published
    Assert-Condition ($script:previewLabel -eq '2026-01-01 00:00:00 +08:00') 'The explicit local backup did not reach GUI preview.'
    Assert-Condition (([IO.File]::ReadAllText((Join-Path $targetFolder 'same-time.txt'))) -eq 'old') 'Cancel modified a target.'
    Assert-Condition (-not (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'DeskPort\pre-restore'))) 'Cancel created a snapshot.'
    Assert-Condition ($script:installAttempts.Count -eq 0) 'Restore automatically ran the installer.'
    $installResults = @(InstallSelected -OneClick -Packages @(
        [pscustomobject]@{id='Git.Git';name='Git'},
        [pscustomobject]@{id='Apache.Maven';name='Maven'},
        [pscustomobject]@{id='DBeaver.DBeaver';name='DBeaver'}
    ))
    Assert-Condition ($installResults.Count -eq 3 -and -not $installResults[0].error -and $installResults[1].error -match '7' -and
        -not $installResults[2].error -and $script:installAttempts.Count -eq 3) 'Installation did not preserve individual outcomes or continue after failure.'
    $script:retryInstallResults = $installResults
    $script:previewCalls = 0
    Restore -OneClick
    Assert-Condition ($script:previewCalls -eq 2 -and $script:previewInstallResults.Count -eq 3 -and $script:installAttempts.Count -eq 3) 'Installation results did not reach a new confirmation.'
    $script:retryInstallResults = $null

    $dbeaverSet = Join-Path (BackupRoot) 'DeskPortBackup_20251230_000000_000'
    $dbeaverPayload = Join-Path $dbeaverSet 'payload\scripts'
    $dbeaverInstall = Join-Path $env:LOCALAPPDATA 'DBeaver-fixture'
    $general = Join-Path $env:APPDATA 'DBeaverData\workspace6\General'
    $scriptsTarget = Join-Path $general 'Scripts'
    $redirectedScripts = Join-Path $fixture 'redirected-scripts'
    New-Item -ItemType Directory -Path $dbeaverPayload,$dbeaverInstall,$general,$redirectedScripts -Force | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $dbeaverInstall 'dbeaver.exe'),[byte[]]@())
    [IO.File]::WriteAllText((Join-Path $dbeaverPayload 'example.sql'),'new SQL')
    [IO.File]::WriteAllText((Join-Path $redirectedScripts 'example.sql'),'existing SQL')
    [IO.File]::WriteAllText((Join-Path $dbeaverSet 'payload\ui.txt'),'new UI')
    $dbeaverManifest = @{formatVersion='2.0';sourceComputer='DeskPort-Fixture';items=@(
        @{module='dbeaver';item='sqlScripts';entryIndex=0;kind='Directory';canRestore=$true;portablePath='%APPDATA%\DBeaverData\workspace6\General\Scripts';payloadRelative='payload/scripts'}
        @{module='dbeaver';item='uiSettings';entryIndex=0;kind='File';canRestore=$true;portablePath='%APPDATA%\DBeaverData\workspace6\ui.txt';payloadRelative='payload/ui.txt'}
    )}
    Write-TestManifest $dbeaverSet $dbeaverManifest
    New-Item -ItemType Junction -Path $scriptsTarget -Value $redirectedScripts | Out-Null
    try {
        $script:decision = 'OK'
        Restore $dbeaverSet -OneClick
        $skippedScripts = $script:previewSkipped | Where-Object item -eq 'sqlScripts'
        $dbeaverReport = Get-ChildItem -LiteralPath $script:reportDir -File -Filter 'restore_*.json' |
            Sort-Object Name -Descending | Select-Object -First 1 | Get-Content -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Condition ($skippedScripts.status -eq 'skipped' -and $skippedScripts.reason.Contains($scriptsTarget) -and
            ($dbeaverReport | Where-Object item -eq 'sqlScripts').reason -eq $skippedScripts.reason) 'The redirected SQL folder was not identified in preview and report.'
        Assert-Condition (($dbeaverReport | Where-Object item -eq 'uiSettings').status -eq 'restored' -and
            [IO.File]::ReadAllText((Join-Path (Split-Path -Parent $general) 'ui.txt')) -eq 'new UI') 'The redirected SQL folder blocked another DBeaver item.'
        Assert-Condition ([IO.File]::ReadAllText((Join-Path $redirectedScripts 'example.sql')) -eq 'existing SQL') 'Restore modified the redirected SQL folder.'
    } finally {
        [IO.Directory]::Delete($scriptsTarget)
    }

    # A user-selected folder and file follow the target profile; keep the original test sets untouched.
    . (Join-Path $Base 'MigrationSettings.ps1')
    $customConfig = '{"modules":{}}' | ConvertFrom-Json
    $oldApp = $env:APPDATA
    $oldMode = $Mode
    $oldConfigPath = $ConfigPath
    try {
        $env:APPDATA=Join-Path $fixture 'from'
        $customDir = Join-Path $env:APPDATA 'MyApp\settings'
        [void][IO.Directory]::CreateDirectory($customDir)
        $customFile = Join-Path $env:APPDATA 'MyApp\layout.ini'
        [IO.File]::WriteAllText($customFile,'file data')
        [IO.File]::WriteAllText((Join-Path $customDir 'favorite.txt'),'folder data')
        [IO.File]::WriteAllText((Join-Path $customDir '.env'),'excluded')
        [IO.File]::WriteAllText((Join-Path $customDir 'token.txt'),'excluded')
        $added = AddCustomSetting $customConfig $customDir
        $fileRule = AddCustomSetting $customConfig $customFile
        Assert-Condition ($added.Value.items.settings.path -eq '%APPDATA%\MyApp\settings') 'Custom path was not portable.'
        try { AddCustomSetting $customConfig $customDir; throw 'Accepted a duplicate.' } catch { if ($_.Exception.Message -notmatch '重叠') { throw } }
        foreach ($invalid in 'C:\Windows\config','%APPDATA%\..\outside','%USERPROFILE%\.ssh\config','%APPDATA%\JetBrains\IdeaIC\options','%APPDATA%\MyApp\.env','%APPDATA%\MyApp\token.txt','%APPDATA%\MyApp\secret.json','%APPDATA%\MyApp\Startup\sample.ini','%APPDATA%\MyApp\run.exe') {
            $blocked=$false
            try { [void](ResolveCustomSetting $invalid 'File') } catch { $blocked=$true }
            Assert-Condition $blocked "Unsafe selection accepted: $invalid"
        }
        try { AddCustomSetting $customConfig (Join-Path $customDir 'favorite.txt'); throw 'Accepted nested file.' }
        catch { if ($_.Exception.Message -notmatch '重叠') { throw } }
        $fileRule.Value.items.settings.backup=$false
        Assert-Condition (-not (GetSpecs $customConfig | Where-Object Module -eq $fileRule.Name)) 'Disabled custom file was included.'
        $fileRule.Value.items.settings.backup=$true
        $ConfigPath=Join-Path $fixture 'custom.json'
        $customJson = $customConfig | ConvertTo-Json -Depth 12
        Set-Content -LiteralPath $ConfigPath -Value $customJson -Encoding UTF8
        $Mode='Package'
        $customSet = Backup -OneClick -ConfigJson $customJson
        $isolatedSet = Join-Path $fixture 'custom-set'
        [IO.Directory]::Move($customSet,$isolatedSet)
        $env:APPDATA=Join-Path $fixture 'to'
        try { [void](GetSpecs $customConfig -RequireCustom); throw 'Missing custom configuration was ignored.' }
        catch { if ($_.Exception.Message -notmatch '找不到自定义配置') { throw } }
        $Mode='Import'
        $script:decision='OK'
        Restore $isolatedSet -OneClick
        Assert-Condition ($script:previewPlan.Count -eq 2 -and
            [IO.File]::ReadAllText((Join-Path $env:APPDATA 'MyApp\layout.ini')) -eq 'file data' -and
            [IO.File]::ReadAllText((Join-Path $env:APPDATA 'MyApp\settings\favorite.txt')) -eq 'folder data' -and
            -not (Get-ChildItem -LiteralPath $isolatedSet -Recurse -File -Force | Where-Object Name -in '.env','token.txt')) 'Custom transfer failed.'
        & (Join-Path $script:snapshot 'RollbackRestore.ps1')
        Assert-Condition (-not (Test-Path -LiteralPath (Join-Path $env:APPDATA 'MyApp\layout.ini'))) 'Custom undo failed.'
        Write-Host 'PASS: custom file and folder, exclusions, duplicate rejection, portable restore and rollback.'
    } finally {
        $env:APPDATA=$oldApp
        $ConfigPath=$oldConfigPath
        $Mode=$oldMode
    }
    $script:decision = 'OK'
    $script:injectReadFailure = $true
    function Get-FileHash {
        param([string]$LiteralPath,[string]$Algorithm)
        if ($script:injectReadFailure -and $LiteralPath -eq (Join-Path $targetFolder '00-unreadable.txt')) {
            throw 'Simulated target read failure.'
        }
        Microsoft.PowerShell.Utility\Get-FileHash -LiteralPath $LiteralPath -Algorithm $Algorithm
    }
    function Copy-Item {
        param([string]$LiteralPath,[string]$Destination,[switch]$Force)
        if ($LiteralPath -eq (Join-Path $targetFolder '01-snapshot-fails.txt')) {
            throw 'Simulated snapshot failure.'
        }
        if ($LiteralPath -eq (Join-Path $sourceFolder 'failed.txt') -and (Split-Path -Leaf $Destination) -like '.DeskPort-*.tmp') {
            [IO.File]::WriteAllText($Destination,'simulated partial copy')
            return
        }
        Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Force:$Force
    }
    $failed = $false
    try { Restore -OneClick } catch {
        if (-not $script:RestoreResultShown -or ($script:result | Where-Object item -eq 'scripts').status -ne 'failed') { throw }
        $failed = $true
    }
    $script:injectReadFailure = $false
    Assert-Condition $failed 'The injected failures were not reported.'
    $savedReport = Get-ChildItem -LiteralPath $script:reportDir -File -Filter 'restore_*.json' |
        Sort-Object Name -Descending | Select-Object -First 1 | Get-Content -Raw -Encoding UTF8 | ConvertFrom-Json
    $directoryResult = $savedReport | Where-Object item -eq 'scripts'
    Assert-Condition ($directoryResult.filesRestored -eq 4 -and $directoryResult.filesFailed -eq 3 -and
        $directoryResult.filesUnchanged -eq 1 -and $directoryResult.error -match '00-unreadable\.txt' -and
        $directoryResult.error -match '01-snapshot-fails\.txt' -and $directoryResult.error -match '\\failed\.txt') 'The report omitted per-file results.'
    Assert-Condition (($script:result | Where-Object item -eq 'profile').status -eq 'restored') 'Restore did not continue after a failed item.'
    Assert-Condition (([IO.File]::ReadAllText((Join-Path $targetFolder 'same-time.txt'))) -eq 'new') 'A changed file with equal size and timestamp was skipped.'
    Assert-Condition (([IO.File]::ReadAllText((Join-Path $targetFolder 'failed.txt'))) -eq 'keep') 'Partial staging damaged the original.'
    foreach ($name in '00-unreadable.txt','01-snapshot-fails.txt') {
        Assert-Condition (([IO.File]::ReadAllText((Join-Path $targetFolder $name))) -eq 'keep') "A failed preparation modified a file: $name"
    }
    foreach ($name in '.env.local','.ssh') {
        Assert-Condition (-not (Test-Path -LiteralPath (Join-Path $targetFolder $name))) "A private path was restored: $name"
    }
    Assert-Condition (Test-Path -LiteralPath (Join-Path $targetFolder 'empty') -PathType Container) 'An empty directory was omitted.'
    $manifestPath = Join-Path $script:snapshot 'rollback.json'
    $undo = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $undoneNames = @($undo | ForEach-Object { Split-Path -Leaf $_.target })
    Assert-Condition ($undo.Count -eq 5 -and -not @($undoneNames | Where-Object { $_ -in 'failed.txt','untouched.txt','00-unreadable.txt','01-snapshot-fails.txt' }).Count) 'The rollback manifest contains unchanged or failed files.'

    [IO.File]::WriteAllText((Join-Path $targetFolder 'edited-later.txt'),'user edit')
    $altered = $undo | Where-Object target -Like '*\changed-snapshot.txt'
    [IO.File]::WriteAllText($altered.snapshot,'changed snapshot')
    $legacy = $undo | Where-Object target -Like '*\same-time.txt'
    $legacy.PSObject.Properties.Remove('originalHash')
    ConvertTo-Json -InputObject @($undo | ForEach-Object { $_ }) -Depth 6 |
        Set-Content -LiteralPath $manifestPath -Encoding UTF8
    & (Join-Path $script:snapshot 'RollbackRestore.ps1')
    Assert-Condition (([IO.File]::ReadAllText((Join-Path $targetFolder 'same-time.txt'))) -eq 'old') 'Rollback did not restore the original file.'
    Assert-Condition (([IO.File]::ReadAllText((Join-Path $targetFolder 'edited-later.txt'))) -eq 'user edit') 'Rollback changed a user edit.'
    Assert-Condition (([IO.File]::ReadAllText((Join-Path $targetFolder 'changed-snapshot.txt'))) -eq 'updated') 'Rollback used a modified snapshot.'
    Assert-Condition (Test-Path -LiteralPath (Join-Path $targetFolder 'local-only.txt')) 'A target-only file was removed.'
    Assert-Condition (-not (Test-Path -LiteralPath (Join-Path $targetFolder 'added.txt'))) 'Rollback did not remove a newly created file.'

    $reportSet = Join-Path (BackupRoot) 'DeskPortBackup_20251231_000000_000'
    $reportTarget = Join-Path $env:USERPROFILE 'report-target.ps1'
    $reports = Join-Path (BackupRoot) 'reports'
    New-Item -ItemType Directory -Path (Join-Path $reportSet 'payload'),(Join-Path $env:USERPROFILE 'conflict.ps1') | Out-Null
    [IO.File]::WriteAllText((Join-Path $reportSet 'payload\profile.ps1'),'restored')
    $reportManifest = @{formatVersion='2.0';sourceComputer='DeskPort-Fixture';items=@(
        @{module='powershell';item='profile';entryIndex=0;kind='File';canRestore=$true;portablePath='%USERPROFILE%\conflict.ps1';payloadRelative='payload/profile.ps1'},
        @{module='powershell';item='profile';entryIndex=1;kind='File';canRestore=$true;portablePath='%USERPROFILE%\report-target.ps1';payloadRelative='payload/profile.ps1'}
    )}
    Write-TestManifest $reportSet $reportManifest
    function New-Item {
        param([string]$ItemType,[string[]]$Path,[switch]$Force)
        if ($script:reportFault -eq 'directory' -and $Path -contains $reports) { throw 'Simulated report directory failure.' }
        Microsoft.PowerShell.Management\New-Item -ItemType $ItemType -Path $Path -Force:$Force
    }
    function Set-Content {
        param([Parameter(ValueFromPipeline=$true)]$Value,[string]$LiteralPath,[string]$Encoding)
        process {
            if ($script:reportFault -eq 'json' -and $LiteralPath -like "$reports\restore_*.json") { throw 'Simulated report JSON failure.' }
            Microsoft.PowerShell.Management\Set-Content -LiteralPath $LiteralPath -Value $Value -Encoding $Encoding
        }
    }
    foreach ($fault in 'directory','json') {
        $script:reportFault = $fault
        [IO.File]::WriteAllText($reportTarget,'original')
        try { Restore $reportSet -OneClick; throw 'An injected report failure did not propagate.' }
        catch { if ($_.Exception.Message -notlike "*Simulated report $fault failure.*") { throw } }
        Assert-Condition ($script:RestoreResultShown -and -not $script:reportDir -and $script:reportError -match "Simulated report $fault failure" -and
            (Test-Path -LiteralPath (Join-Path $script:snapshot 'rollback.json'))) 'Report failure hid the GUI result or rollback.'
        Assert-Condition ($script:previewPlan.Count -eq 1 -and $script:previewSkipped[0].target -like '*\conflict.ps1' -and
            ([IO.File]::ReadAllText($reportTarget)) -eq 'restored') 'A target type conflict prevented recovery of another item.'
        & (Join-Path $script:snapshot 'RollbackRestore.ps1')
        Assert-Condition (([IO.File]::ReadAllText($reportTarget)) -eq 'original') 'Rollback was unusable after report failure.'
    }
    $script:reportFault = $null

    $script:decision = 'Cancel'
    $script:previewLabel = $null
    [IO.File]::WriteAllText((Join-Path $incomplete 'manifest.json'),'{}')
    ConvertTo-Json -InputObject @(@{file='manifest.json';sha256=('0' * 64)}) |
        Set-Content -LiteralPath (Join-Path $incomplete 'sha256.json') -Encoding UTF8
    try { Restore -OneClick; throw 'A corrupted published package passed verification.' }
    catch { if ($_.Exception.Message -notlike '*manifest.json*') { throw } }
    Assert-Condition (-not $script:previewLabel) 'A corrupted package entered preview or silently fell back.'
    Restore $published -OneClick
    Assert-Condition ([bool]$script:previewLabel) 'An explicitly selected older package did not enter preview.'

    $jdkSet = Join-Path (BackupRoot) 'DeskPortBackup_20260103_000000_000'
    $jdkRelative = 'payload/jdk/inventory/entry0'
    $jdkFolder = Join-Path $jdkSet $jdkRelative
    [void][IO.Directory]::CreateDirectory($jdkFolder)
    $inventoryFile = Join-Path $jdkFolder 'jdk-inventory.json'
    @{
        javaHome='C:\fixture-jdk8'
        commands=@(@{name='java';version='21.0.2';path='C:\fixture-jdk21\bin\java.exe'})
        javaHomeCommands=@(@{name='javac';version='1.8.0_402';path='C:\fixture-jdk8\bin\javac.exe'})
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $inventoryFile -Encoding UTF8
    $jdkManifest = @{
        formatVersion='2.0';createdAt='2026-01-03T01:02:03+08:00';sourceComputer='DeskPort-Fixture'
        items=@(@{module='jdk';item='inventory';entryIndex=0;kind='Generated';canRestore=$false;payloadRelative=$jdkRelative})
    }
    $jdkManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $jdkSet 'manifest.json') -Encoding UTF8
    $jdkHashes = @(GetBackupFiles $jdkSet | ForEach-Object {
        @{file=$_.FullName.Substring($jdkSet.Length + 1);sha256=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash}
    })
    ConvertTo-Json -InputObject $jdkHashes | Set-Content -LiteralPath (Join-Path $jdkSet 'sha256.json') -Encoding UTF8
    Restore $jdkSet -OneClick
    Assert-Condition ($script:previewLabel -eq '2026-01-03 01:02:03 +08:00' -and $script:previewPlan.Count -eq 0 -and
        $script:previewJdk -match 'PATH java.*21\.0\.2' -and $script:previewJdk -match 'JAVA_HOME javac.*1\.8\.0_402' -and
        $script:previewJdk.Contains('C:\fixture-jdk8')) 'The JDK-only package did not reach a read-only preview.'
    $packageSummary = GetMigrationPackageSummary $jdkSet
    Assert-Condition ($packageSummary -match '2026-01-03 01:02:03 \+08:00' -and $packageSummary -match 'JDK') 'The package summary omitted manifest metadata.'
    '{"commands":[{"name":"java","path":"C:\\fixture-jdk8\\bin\\java.exe"}]}' | Set-Content -LiteralPath $inventoryFile -Encoding UTF8
    Assert-Condition ((GetJdkBackupDetails $jdkManifest $jdkSet).Contains('fixture-jdk8')) 'The legacy inventory omitted the command path.'
    'invalid inventory fixture' | Set-Content -LiteralPath $inventoryFile -Encoding UTF8
    Assert-Condition ((GetJdkBackupDetails $jdkManifest $jdkSet) -like '无法显示旧电脑 JDK 清单*') 'A malformed inventory did not produce a readable failure.'

    $powerShellSet = Join-Path (BackupRoot) 'DeskPortBackup_20260105_000000_000'
    $powerShellRelative = 'payload/powershell/inventory/entry0'
    $powerShellFolder = Join-Path $powerShellSet $powerShellRelative
    [void][IO.Directory]::CreateDirectory($powerShellFolder)
    [IO.File]::WriteAllText((Join-Path $powerShellFolder 'powershell-inventory.json'),'{"version":"5.1","edition":"Desktop","profile":"fixture.ps1","modules":[{"Name":"FixtureModule","Version":{"Major":1,"Minor":2,"Build":-1,"Revision":-1},"Path":"fixture.psm1"}]}')
    $powerShellManifest = @{formatVersion='2.0';sourceComputer='DeskPort-Fixture';items=@(
        @{module='powershell';item='inventory';entryIndex=0;kind='Generated';canRestore=$false;payloadRelative=$powerShellRelative}
    )}
    Write-TestManifest $powerShellSet $powerShellManifest
    Restore $powerShellSet -OneClick
    Assert-Condition ($script:previewPlan.Count -eq 0 -and $script:previewPowerShell -match '5\.1 Desktop' -and
        $script:previewPowerShell -match 'FixtureModule 1\.2') 'A PowerShell-only package did not reach a read-only preview.'

    $idea = Join-Path $fixture 'idea-options'
    New-Item -ItemType Directory -Path (Join-Path $idea 'windows') -Force | Out-Null
    foreach ($name in 'EDITOR.XML','windows\keymap.xml','jdk.table.xml','github-copilot.xml') {
        [IO.File]::WriteAllText((Join-Path $idea $name),'<application/>')
    }
    $zip = NewIdeaImportArchive $idea
    $archive = [IO.Compression.ZipFile]::OpenRead($zip)
    try {
        $names = @($archive.Entries | ForEach-Object FullName)
        Assert-Condition ($names.Count -eq 3 -and 'IntelliJ IDEA Global Settings' -cin $names -and
            'options/editor.xml' -cin $names -and 'options/windows/keymap.xml' -cin $names) 'The IDEA import ZIP marker or allowlist is incorrect.'
    } finally { $archive.Dispose() }

    $gitConfig = Join-Path $fixture '.gitconfig'
    $gitName = -join ([char]27979,[char]35797)
    [IO.File]::WriteAllText($gitConfig,"[user]`n  name = $gitName`n[http]`n  extraheader = Authorization: fixture-token",[Text.UTF8Encoding]::new($false))
    $gitBackup = SafeContent $gitConfig 'Git'
    Assert-Condition ($gitBackup.Contains($gitName) -and $gitBackup -notmatch 'fixture-token') 'The Git transform changed UTF-8 text or retained a credential.'
    Assert-Condition (-not (GetJdkVersion 'java' (Join-Path $fixture 'missing.exe'))) 'A missing Java executable yielded a version.'

    & {
        $originalPath = $env:PATH
        $originalJavaHome = $env:JAVA_HOME
        try {
            $pathBin = Join-Path $fixture 'path-jdk\bin'
            $env:JAVA_HOME = Join-Path $fixture 'home-jdk'
            $homeBin = Join-Path $env:JAVA_HOME 'bin'
            foreach ($bin in $pathBin,$homeBin) {
                [void][IO.Directory]::CreateDirectory($bin)
                foreach ($name in 'java.exe','javac.exe') { [IO.File]::WriteAllBytes((Join-Path $bin $name),[byte[]]@()) }
            }
            $env:PATH = $pathBin
            function GetJdkVersion([string]$Name,[string]$Path) {
                if ((Split-Path -Parent $Path) -eq $pathBin) { return '21.0.2' }
                return '1.8.0_402'
            }
            $jdk = GeneratedData 'jdk' 'inventory'
            Assert-Condition ($jdk.commands.Count -eq 2 -and $jdk.javaHomeCommands.Count -eq 2) 'The JDK inventory is missing PATH or JAVA_HOME programs.'
            Assert-Condition (($jdk.commands | Where-Object name -eq 'java').version -eq '21.0.2' -and
                ($jdk.javaHomeCommands | Where-Object name -eq 'javac').version -eq '1.8.0_402') 'The JDK inventory mixed the PATH and JAVA_HOME versions.'
            $environment = GeneratedData 'jdk' 'environment'
            Assert-Condition (-not $environment.PSObject.Properties['javaHomeCommands'] -and
                -not $environment.commands[0].PSObject.Properties['version']) 'The environment-only item changed schema.'
        } finally {
            $env:PATH = $originalPath
            $env:JAVA_HOME = $originalJavaHome
        }
    }
    Write-Host 'PASS: syntax, ZIP creation, extraction and archive replacement, package selection, cancel, file checks, isolated recovery and rollback, report failures, target conflicts and junctions, install outcomes and preview refresh, IDEA ZIP, Git UTF-8, and inventory previews.'
} finally {
    $env:LOCALAPPDATA = $originalLocalAppData
    $env:APPDATA = $originalAppData
    $env:DBEAVER_DATA = $originalDBeaverData
    $env:DBEAVER_WORKSPACE = $originalDBeaverWorkspace
    $env:USERPROFILE = $originalUserProfile
    $resolved = (Resolve-Path -LiteralPath $fixture).Path
    if ((Split-Path -Parent $resolved) -eq $temporaryRoot -and (Split-Path -Leaf $resolved) -match '^test-deskport-engine-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
