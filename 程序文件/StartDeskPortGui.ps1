#requires -Version 5.1
param(
    [ValidateSet('Wizard','Import')]
    [string]$Mode = 'Wizard',
    [switch]$SingleFile
)

$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path $PSScriptRoot 'DeskPort.ps1'
$start = [Diagnostics.ProcessStartInfo]::new((Join-Path $PSHOME 'powershell.exe'))
$start.Arguments = '-NoProfile -STA -ExecutionPolicy RemoteSigned -File "{0}" -Mode {1}' -f $scriptPath,$Mode
if ($Mode -eq 'Import') { $start.Arguments += ' -Gui' }
if ($SingleFile) { $start.Arguments += ' -SingleFile' }
$start.WorkingDirectory = $PSScriptRoot
$start.UseShellExecute = $false
$start.CreateNoWindow = $true

# A separate process can show WPF without inheriting the hidden startup style.
$process = [Diagnostics.Process]::Start($start)
try {
    $process.WaitForExit()
    exit $process.ExitCode
} finally { $process.Dispose() }
