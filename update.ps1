#Requires -Version 5.1
[CmdletBinding()]
param([string]$InstallDir, [string]$SourceDirectory, [switch]$Rollback)
$ErrorActionPreference = 'Stop'
if (!$InstallDir) {
    $InstallDir = Join-Path $env:LOCALAPPDATA 'Programs\mmm-lobster'
    if ($PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot '.mmm-lobster.json'))) { $InstallDir = $PSScriptRoot }
}
$record = Get-Content -LiteralPath (Join-Path $InstallDir '.mmm-lobster.json') -Encoding UTF8 -Raw | ConvertFrom-Json
if ($record.product -cne 'saifandhappy/lobster' -or $record.release -cnotmatch '^app-[0-9a-f]{32}$') { throw 'Invalid Lobster installation record.' }
$action = if ($Rollback) { 'Rollback' } else { 'Update' }
& (Join-Path (Join-Path $InstallDir $record.release) 'install.ps1') -Action $action -InstallDir $InstallDir -SourceDirectory $SourceDirectory
