#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('Install','Update','Uninstall')][string]$Action = 'Install',
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Programs\mmm-lobster'),
    [string]$SourceDirectory,
    [switch]$SkipDependencies,
    [switch]$NoPath
)
$ErrorActionPreference = 'Stop'
$InstallDir = [IO.Path]::GetFullPath($InstallDir).TrimEnd('\')
if (-not $InstallDir -or $InstallDir -eq [IO.Path]::GetPathRoot("$InstallDir\").TrimEnd('\')) {
    throw 'Choose a dedicated installation directory.'
}
$marker = Join-Path $InstallDir '.mmm-lobster.json'
$payload = @('lobster.sh','lobster_sources.py','lobster_runtime.py','lobster-progress.lua',
             'install.ps1','update.ps1','uninstall.ps1','windows-run.ps1')
$commands = [ordered]@{'lobster.cmd'='windows-run.ps1'; 'lobster-update.cmd'='update.ps1'; 'lobster-uninstall.cmd'='uninstall.ps1'}
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Read-Install {
    if (Test-Path -LiteralPath $marker -PathType Leaf) {
        $record = Get-Content -LiteralPath $marker -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($record.product -cne 'saifandhappy/lobster' -or $record.release -cnotmatch '^app-[0-9a-f]{32}$') {
            throw "Unrecognized installation record in $InstallDir."
        }
        return $record
    }
}

function Test-ReparsePoint([string]$Path) {
    (Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint
}

function Clear-Release([string]$Name) {
    if ($Name -cnotmatch '^app-[0-9a-f]{32}$') { throw 'Invalid release directory.' }
    $folder = Join-Path $InstallDir $Name
    if ((Test-Path -LiteralPath $folder -PathType Container) -and !(Test-ReparsePoint $folder)) {
        foreach ($file in $payload) {
            $path = Join-Path $folder $file
            if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path -Force }
        }
        if (!(Get-ChildItem -LiteralPath $folder -Force)) { [IO.Directory]::Delete($folder) }
    }
}

function Set-AtomicText([string]$Path, [string]$Text) {
    $temp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temp, $Text, $utf8)
        if ([IO.File]::Exists($Path)) {
            # PowerShell 5.1 converts a null string parameter to an empty path.
            [IO.File]::Replace($temp, $Path, [System.Management.Automation.Language.NullString]::Value)
        } else {
            [IO.File]::Move($temp, $Path)
        }
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

function Install-Dependency([string]$Package) {
    if ($SkipDependencies -or !(Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        throw "Install $Package and rerun the installer."
    }
    & winget.exe install --id $Package --exact --source winget --accept-source-agreements --accept-package-agreements | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "WinGet could not install $Package (exit $LASTEXITCODE)." }
    # The current shell predates the installer's PATH changes.
    $env:Path += ';' + [Environment]::GetEnvironmentVariable('Path','Machine') +
                 ';' + [Environment]::GetEnvironmentVariable('Path','User')
}

function Find-Python {
    $commands = Get-Command python.exe,python3.exe -All -ErrorAction SilentlyContinue
    $candidates = @($commands | ForEach-Object { $_.Source } | Where-Object { $_ -and $_ -notlike '*\Microsoft\WindowsApps\*' })
    $candidates += @(Get-Item "$env:LOCALAPPDATA\Programs\Python\Python*\python.exe" -ErrorAction SilentlyContinue |
                     ForEach-Object { $_.FullName })
    foreach ($exe in $candidates) {
        & $exe -c 'import sys; sys.exit(sys.version_info < (3,8))' 2>$null
        if ($LASTEXITCODE -eq 0) { return $exe }
    }
    $py = Get-Command py.exe -ErrorAction SilentlyContinue
    if ($py -and $py.Source -notlike '*\Microsoft\WindowsApps\*') {
        $exe = & $py.Source -3 -c 'import sys; print(sys.executable) if sys.version_info >= (3,8) else sys.exit(1)' 2>$null
        if ($LASTEXITCODE -eq 0 -and $exe -and (Test-Path -LiteralPath $exe -PathType Leaf)) { return $exe }
    }
}

function Get-GitBash {
    if (!(Get-Command git.exe -ErrorAction SilentlyContinue)) { Install-Dependency 'Git.Git' }
    $gitCore = & git.exe --exec-path
    if ($LASTEXITCODE -ne 0 -or !$gitCore) { throw 'Git for Windows is required.' }
    $bash = [IO.Path]::GetFullPath((Join-Path $gitCore '..\..\..\bin\bash.exe'))
    if (!(Test-Path -LiteralPath $bash -PathType Leaf)) { throw 'Install Git for Windows, including Git Bash.' }
    return $bash
}

$record = Read-Install
if (!$record -and $Action -eq 'Uninstall') { Write-Host "Lobster is already uninstalled from $InstallDir."; return }
if (!$record -and $Action -eq 'Update') { throw "Lobster is not installed in $InstallDir." }
if (!$PSBoundParameters.ContainsKey('SkipDependencies') -and $record) { $SkipDependencies = $record.skippedDependencies }
if ($Action -ne 'Uninstall' -and !$SourceDirectory) {
    if ($Action -eq 'Install' -and $PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'lobster.sh'))) {
        $SourceDirectory = $PSScriptRoot
    } else {
        # A single checkout keeps the installer, launcher and runtime at one revision.
        $null = Get-GitBash
        $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
        $name = 'mmm-lobster-' + [guid]::NewGuid().ToString('N')
        $checkout = Join-Path $tempRoot $name
        try {
            & git.exe -c core.autocrlf=false clone --depth 1 --single-branch --branch main --quiet https://github.com/saifandhappy/lobster.git $checkout
            if ($LASTEXITCODE -ne 0) { throw 'Could not fetch Lobster from GitHub.' }
            & (Join-Path $checkout 'install.ps1') -Action $Action -InstallDir $InstallDir -SourceDirectory $checkout -SkipDependencies:$SkipDependencies -NoPath:$NoPath
            return
        } finally {
            if (Test-Path -LiteralPath $checkout) {
                $actual = (Get-Item -LiteralPath $checkout -Force).FullName
                if ($actual -ne [IO.Path]::GetFullPath((Join-Path $tempRoot $name)) -or (Test-ReparsePoint $actual)) {
                    throw 'Unexpected temporary checkout location.'
                }
                Remove-Item -LiteralPath $actual -Recurse -Force
            }
        }
    }
}
if (Test-Path -LiteralPath $InstallDir) {
    if (Test-ReparsePoint $InstallDir) { throw 'Choose an installation directory that is not a junction or link.' }
    if (!$record -and (Get-ChildItem -LiteralPath $InstallDir -Force)) {
        throw "Choose an empty installation directory. $InstallDir contains other files."
    }
} else { [void][IO.Directory]::CreateDirectory($InstallDir) }
$lockPath = Join-Path $InstallDir '.lobster-lock'
$lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
$newRelease = $null
try {
    $record = Read-Install
    if ($Action -eq 'Uninstall') {
        if ($record.pathAdded) {
            $entries = [Environment]::GetEnvironmentVariable('Path','User') -split ';'
            $kept = @($entries | Where-Object { $_.TrimEnd('\') -ine $InstallDir })
            [Environment]::SetEnvironmentVariable('Path', ($kept -join ';'), 'User')
        }
        foreach ($name in $record.releases) { Clear-Release $name }
        foreach ($file in @($commands.Keys) + @($commands.Values) + '.mmm-lobster.json') {
            $path = Join-Path $InstallDir $file
            if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path -Force }
        }
        Write-Host 'Uninstalled Lobster. Your settings, history, and shared programs are preserved.'
        return
    }

    $bash = Get-GitBash
    $python = Find-Python
    if (!$python) {
        Install-Dependency 'Python.Python.3.13'
        $python = Find-Python
        if (!$python) { throw 'Python 3.8 or newer is required. Add python.exe to PATH and try again.' }
    }
    if (!$SkipDependencies) {
        foreach ($dep in @(@('fzf','junegunn.fzf'), @('mpv','mpv-player.mpv-CI.MSVC'), @('ffmpeg','Gyan.FFmpeg.Essentials'))) {
            if (!(Get-Command "$($dep[0]).exe" -ErrorAction SilentlyContinue)) {
                Install-Dependency $dep[1]
                if (!(Get-Command "$($dep[0]).exe" -ErrorAction SilentlyContinue)) {
                    throw "Add $($dep[0]).exe to PATH and rerun the installer."
                }
            }
        }
    }
    $newRelease = 'app-' + [guid]::NewGuid().ToString('N')
    $folder = Join-Path $InstallDir $newRelease
    [void][IO.Directory]::CreateDirectory($folder)
    foreach ($file in $payload) {
        $destination = Join-Path $folder $file
        Copy-Item -LiteralPath (Join-Path $SourceDirectory $file) -Destination $destination
        if (!([IO.FileInfo]$destination).Length) { throw "Empty runtime file: $file" }
    }
    $scriptPath = Join-Path $folder 'lobster.sh'
    [IO.File]::WriteAllText($scriptPath, [IO.File]::ReadAllText($scriptPath).Replace("`r`n","`n"), $utf8)
    & $bash --noprofile --norc -n ($scriptPath.Replace('\','/'))
    if ($LASTEXITCODE -ne 0) { throw 'The downloaded shell script failed validation.' }
    $changed = !$record
    if ($record) {
        foreach ($file in $payload) {
            $installedFile = Join-Path (Join-Path $InstallDir $record.release) $file
            if (!(Test-Path -LiteralPath $installedFile -PathType Leaf) -or
                ![string]::Equals([IO.File]::ReadAllText((Join-Path $folder $file)),
                                  [IO.File]::ReadAllText($installedFile), [StringComparison]::Ordinal)) {
                $changed = $true
                break
            }
        }
    }
    $release = if ($changed) { $newRelease } else { $record.release }
    foreach ($file in $commands.Values) {
        Set-AtomicText (Join-Path $InstallDir $file) ([IO.File]::ReadAllText((Join-Path $folder $file)))
    }
    foreach ($cmd in $commands.Keys) {
        $call = """%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"" -NoLogo -NoProfile -ExecutionPolicy Bypass -File ""%~dp0$($commands[$cmd])"" %*"
        if ($cmd -eq 'lobster-uninstall.cmd') {
            # Leave this batch context before the uninstaller deletes its wrapper.
            $call = "(goto) 2>nul & $call"
        } else { $call += "`r`nexit /b %errorlevel%" }
        Set-AtomicText (Join-Path $InstallDir $cmd) "@echo off`r`nsetlocal DisableDelayedExpansion`r`n$call`r`n"
    }
    $userPath = [Environment]::GetEnvironmentVariable('Path','User')
    $entries = @($userPath -split ';' | Where-Object { $_ })
    $managePath = !$NoPath -and ($Action -eq 'Install' -or $record.pathAdded)
    $addPath = $managePath -and !($entries | Where-Object { $_.TrimEnd('\') -ieq $InstallDir })
    $releases = @($(if ($record) { $record.releases }); $release) | Select-Object -Unique
    $state = [ordered]@{ product='saifandhappy/lobster'; release=$release; releases=@($releases)
        bash=$bash; python=$python; pathAdded=($addPath -or $record.pathAdded); skippedDependencies=[bool]$SkipDependencies }
    Set-AtomicText $marker ($state | ConvertTo-Json)
    if ($changed) { $newRelease = $null }
    if ($addPath) {
        [Environment]::SetEnvironmentVariable('Path', (($entries + $InstallDir) -join ';'), 'User')
        $env:Path += ";$InstallDir"
    }
    Write-Host "Lobster is ready at $InstallDir\lobster.cmd"
    if ($addPath) { Write-Host 'Open a new terminal and run lobster.' }
} finally {
    try { if ($newRelease) { Clear-Release $newRelease } } finally {
        $lock.Dispose()
        if (!(Test-Path -LiteralPath $marker -PathType Leaf)) {
            [IO.File]::Delete($lockPath)
            if (!(Get-ChildItem -LiteralPath $InstallDir -Force)) { [IO.Directory]::Delete($InstallDir) }
        }
    }
}
