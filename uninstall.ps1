#Requires -Version 5.1
[CmdletBinding()]
param([string]$InstallDir)
$ErrorActionPreference = 'Stop'
if (!$InstallDir) {
    $InstallDir = Join-Path $env:LOCALAPPDATA 'Programs\mmm-lobster'
    if ($PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot '.mmm-lobster.json'))) { $InstallDir = $PSScriptRoot }
}
$marker = Join-Path $InstallDir '.mmm-lobster.json'
if (!(Test-Path -LiteralPath $marker)) { Write-Host "Lobster is already uninstalled from $InstallDir."; return }
$record = Get-Content -LiteralPath $marker -Encoding UTF8 -Raw | ConvertFrom-Json
if ($record.product -cne 'saifandhappy/lobster' -or $record.release -cnotmatch '^app-[0-9a-f]{32}$') { throw 'Invalid Lobster installation record.' }
& (Join-Path (Join-Path $InstallDir $record.release) 'install.ps1') -Action Uninstall -InstallDir $InstallDir
