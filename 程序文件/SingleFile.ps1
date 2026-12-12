function NewDeskPortImage([string]$Stage,[string]$Path) {
    # Use the Windows IMAPI filesystem writer. No disc, driver, mount or admin rights required.
    if (-not ('DeskPort.ImageWriter' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
namespace DeskPort {
    public static class ImageWriter {
        public static void Save(object input, string path, long size) {
            var source = (IStream)input;
            var buffer = new byte[65536];
            var count = Marshal.AllocCoTaskMem(sizeof(int));
            try {
                using (var file = new FileStream(path, FileMode.CreateNew, FileAccess.Write)) {
                    while (size > 0) {
                        int requested = (int)Math.Min(size, buffer.Length);
                        source.Read(buffer, requested, count);
                        int read = Marshal.ReadInt32(count);
                        if (read <= 0 || read > requested) throw new EndOfStreamException();
                        file.Write(buffer, 0, read);
                        size -= read;
                    }
                }
            } finally { Marshal.FreeCoTaskMem(count); }
        }
    }
}
"@
    }
    $image = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
    try {
        $image.FileSystemsToCreate = 3 # ISO 9660 with Joliet
        $image.VolumeName = 'DeskPort'
        $image.FreeMediaBlocks = -1
        $tree = $image.Root
        $tree.AddTree($Stage,$false)
        $result = $image.CreateResultImage()
        $stream = $result.ImageStream
        [DeskPort.ImageWriter]::Save($stream,$Path,([long]$result.TotalBlocks * $result.BlockSize))
    } finally {
        foreach ($obj in $stream,$result,$tree,$image) {
            if ($obj) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($obj) }
        }
    }
}

function TestDeskPortImage([string]$Image,[string]$Stage,[string]$Verified,[string]$SetName) {
    [void][IO.Directory]::CreateDirectory($Verified)
    & "$env:WINDIR\System32\tar.exe" -xf $Image -C $Verified
    if ($LASTEXITCODE -ne 0) { throw '无法读取生成的 ISO，请改用 U 盘迁移。' }
    [void](TestBackupSet (Join-Path $Verified "DeskPort\transfer\$SetName"))
    foreach ($item in GetBackupFiles $Stage -IncludeDirectories) {
        $relative = $item.FullName.Substring($Stage.Length + 1)
        $copy = Join-Path $Verified $relative
        if ($item.PSIsContainer) {
            if (-not [IO.Directory]::Exists($copy)) { throw "ISO 缺失目录，请改用 U 盘迁移。$relative" }
        } elseif (-not [IO.File]::Exists($copy) -or
            (Get-FileHash -LiteralPath $copy).Hash -ne (Get-FileHash -LiteralPath $item.FullName).Hash) {
            throw "ISO 内容不一致，请改用 U 盘迁移。$relative"
        }
    }
}

function NewDeskPortScript([string]$Path,[string]$Zip,[string]$SetName,[string]$Hash) {
    $header = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'RestoreBackup.js.in'))
    $header = $header.TrimEnd().Replace('__HASH__',$Hash).Replace('__SET__',$SetName)
    $writer = [IO.StreamWriter]::new($Path,$false,[Text.Encoding]::ASCII)
    try {
        $writer.WriteLine(($header -replace '\r?\n', [Environment]::NewLine))
        $source = [IO.File]::OpenRead($Zip)
        try {
            $buffer = [byte[]]::new(3KB)
            while (($count = $source.Read($buffer,0,$buffer.Length)) -gt 0) {
                $writer.WriteLine('//' + [Convert]::ToBase64String($buffer,0,$count))
            }
        } finally { $source.Dispose() }
    } finally { $writer.Dispose() }
}

function PublishDeskPortFile([string]$Destination,[string]$Zip,[string]$SetName,[string]$Stage,[switch]$IsoImage) {
    if ($Destination -notmatch '^[A-Za-z]:\\' -or -not [IO.Directory]::Exists($Destination)) {
        throw '保存位置不可用，请检查设备连接。'
    }
    $root = [IO.Path]::GetFullPath($Destination)
    $build = Split-Path -Parent $Zip
    $hash = (Get-FileHash -LiteralPath $Zip -Algorithm SHA256).Hash
    $template = @'
<?xml version="1.0" encoding="UTF-8"?>
<job id="DeskPortRestore">
  <resource id="Archive">__ZIP__</resource>
  <resource id="OpenBackup"><![CDATA[
    $ErrorActionPreference='Stop';
    $env:PSModulePath=(Join-Path $PSHOME 'Modules')+';'+$env:PSModulePath;
    Add-Type -AssemblyName System.IO.Compression.FileSystem;
    $work = Join-Path ([IO.Path]::GetTempPath()) ('DeskPort-' + [guid]::NewGuid().ToString('N'));
    $null = New-Item -ItemType Directory -Path $work;
    $code=1;
    try {
        $zip = Join-Path $work 'backup.zip';
        $reader = [Xml.XmlReader]::Create([IO.Path]::GetFullPath($env:DeskPortFile));
        try {
            if (-not $reader.ReadToFollowing('resource') -or $reader.GetAttribute('id') -ne 'Archive') { throw '未找到备份数据。' };
            $stream = [IO.File]::Open($zip,[IO.FileMode]::CreateNew);
            try {
                $buffer = [byte[]]::new(65536);
                while (($n = $reader.ReadElementContentAsBase64($buffer,0,$buffer.Length)) -gt 0) { $stream.Write($buffer,0,$n) }
            } finally { $stream.Dispose() }
        } finally { $reader.Dispose() };
        if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne '__HASH__') { throw '文件校验失败，请从旧电脑重新复制。' };
        [IO.Compression.ZipFile]::ExtractToDirectory($zip,$work);
        $app = Join-Path $work 'DeskPort';
        $set = Join-Path $app 'transfer\__SET__';
        if ($env:DeskPortCheck -eq '1') {
            & (Join-Path $app 'DeskPort.ps1') -Mode Verify -BackupSet $set;
            $code=0
        } else {
            & (Join-Path $app 'StartDeskPortGui.ps1') -Mode Import -SingleFile;
            $code=$LASTEXITCODE
        }
    } catch {
        if ($env:DeskPortCheck -eq '1') { [Console]::Error.WriteLine($_.Exception.Message) }
        else { Add-Type -AssemblyName PresentationFramework; [void][Windows.MessageBox]::Show($_.Exception.Message,'DeskPort') }
    } finally {
        if ([IO.Path]::GetDirectoryName($work) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and [IO.Path]::GetFileName($work) -match '^DeskPort-[a-f0-9]{32}$') {
            Remove-Item -LiteralPath $work -Recurse -Force
        }
    };
    exit $code
  ]]></resource>
  <script language="JScript"><![CDATA[
    var shell = new ActiveXObject("WScript.Shell");
    var env = shell.Environment("Process");
    var verify = WScript.Arguments.Named.Exists("verify");
    env("DeskPortFile") = WScript.ScriptFullName;
    env("DeskPortCheck") = verify ? "1" : "0";
    var ps = shell.ExpandEnvironmentStrings("%SystemRoot%") + "\\System32\\WindowsPowerShell\\v1.0\\powershell.exe";
    var command = getResource("OpenBackup").replace(/[\r\n]+/g, " ");
    var result = shell.Run('"' + ps + '" -NoProfile -STA -ExecutionPolicy RemoteSigned -Command "' + command + '"', 0, true);
    WScript.Quit(result);
  ]]></script>
</job>
'@
    $parts = $template.Replace('__HASH__',$hash).Replace('__SET__',$SetName) -split '__ZIP__'
    $size = (Get-Item -LiteralPath $Zip).Length
    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($root))
    $expected = 4 * [Math]::Ceiling($size/3) + [Text.Encoding]::UTF8.GetByteCount(($parts -join ''))
    $extension = if ($IsoImage) { 'iso' } elseif ($expected -le 512KB) { 'wsf' } else { 'js' }
    $output = ResolveContainedPath $root "随迁.$extension"
    for ($number = 2; Test-Path -LiteralPath $output; $number++) {
        $output = ResolveContainedPath $root "随迁$number.$extension"
    }
    $built = Join-Path $build "restore.$extension"
    if ($extension -eq 'wsf') {
        $archive = [Convert]::ToBase64String([IO.File]::ReadAllBytes($Zip))
        [IO.File]::WriteAllText($built,($parts[0] + $archive + $parts[1]),[Text.UTF8Encoding]::new($false))
    } elseif ($extension -eq 'js') {
        NewDeskPortScript $built $Zip $SetName $hash
    } else {
        Write-Progress -Activity '生成迁移包' -Status '正在生成并校验免解压镜像'
        NewDeskPortImage $Stage $built
        TestDeskPortImage $built $Stage (Join-Path $build 'image-check') $SetName
    }
    if ($extension -ne 'iso') {
        $check = [Diagnostics.ProcessStartInfo]::new("$env:WINDIR\System32\cscript.exe")
        $check.Arguments = '//B //NoLogo "{0}" /verify' -f $built
        $check.UseShellExecute = $false
        $check.CreateNoWindow = $true
        $check.EnvironmentVariables['TEMP'] = Split-Path -Parent (Split-Path -Parent $built)
        $check.EnvironmentVariables['TMP'] = $check.EnvironmentVariables['TEMP']
        $process = [Diagnostics.Process]::Start($check)
        try {
            $process.WaitForExit()
            if ($process.ExitCode -ne 0) { throw 'Windows 无法打开或校验单文件，请改用 U 盘或导出 ISO 镜像。' }
        } finally { $process.Dispose() }
    }
    if ($drive.AvailableFreeSpace -lt (Get-Item -LiteralPath $built).Length) { throw '剩余空间不足，请选择其他位置。' }
    $pending = ResolveContainedPath $root ('.DeskPort-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::Copy($built,$pending)
        if ((Get-FileHash -LiteralPath $pending).Hash -ne (Get-FileHash -LiteralPath $built).Hash) { throw '写入校验失败，请检查设备。' }
        [IO.File]::Move($pending,$output)
    } finally {
        if ([IO.File]::Exists($pending)) { [IO.File]::Delete($pending) }
    }
    return $output
}