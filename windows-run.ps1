#Requires -Version 5.1
# Called by lobster.cmd. Keep $args unbound so normal CLI switches reach Lobster.
$ErrorActionPreference = 'Stop'
$record = Get-Content -LiteralPath (Join-Path $PSScriptRoot '.mmm-lobster.json') -Encoding UTF8 -Raw | ConvertFrom-Json
if ($record.product -cne 'saifandhappy/lobster' -or $record.release -cnotmatch '^app-[0-9a-f]{32}$') { throw 'Invalid Lobster installation record.' }
$program = Join-Path (Join-Path $PSScriptRoot $record.release) 'lobster.sh'
$env:LOBSTER_PYTHON = $record.python.Replace('\','/')
$env:LOBSTER_WINDOWS_UPDATE = Join-Path $PSScriptRoot 'update.ps1'
$env:PYTHONDONTWRITEBYTECODE = '1'
$env:PYTHONUTF8 = '1'
& $record.bash --noprofile --norc ($program.Replace('\','/')) @args
exit $LASTEXITCODE
